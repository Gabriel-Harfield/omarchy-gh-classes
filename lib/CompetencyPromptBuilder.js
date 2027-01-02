// Prompts for the grid-first correction agent (Gabriel, 2026-09-27):
// unlike the older free-form CorrectionPromptBuilder.js (which asks the
// agent to read a copy and go straight to a 3-paragraph appreciation +
// three continuous grades), this agent's ONLY job is to fill a competency
// grid — choosing exactly one of the 4 CompetencyGrids.COLUMNS levels per
// checkable row, against the grid's own written palier descriptions
// (CompetencyGrids.buildGridRubricText). Writing the appreciation itself
// is then a SEPARATE, already-validated step reusing
// PromptBuilder.buildEvalAppreciationPrompt verbatim, unchanged — see
// [[gh-corrections-plugin]] for why this split (calibration is the hard
// part, not the write-up) tested more reliably than the old single-shot
// prompt on TP 1SCHA Sujet A (2026-09-25/27).

.pragma library

// params: { copyPath, writingMode, sujetPath, corrigePath, niveauClasse,
// bienveillance, complements, gridName, gridRubricText, rows (grid.rows),
// teacherFeedback (texte préparé par Panel.qml quand l'enseignant relance la
// lecture depuis le Log — voir buildTeacherFeedback ci-dessous) }
function buildFillGridPrompt(params) {
  var p = params || {}
  var lines = []
  var writingMode = p.writingMode === "tapuscrit" ? "tapuscrit" : "manuscrit"
  var checkableRows = (p.rows || []).filter(function(r) { return r.checkable })

  lines.push("Tu es un agent de correction pédagogique, invoqué automatiquement et sans supervision humaine immédiate.")
  lines.push("")
  lines.push("## Ta tâche, et UNIQUEMENT celle-ci")
  lines.push("Tu ne rédiges PAS d'appréciation dans cette étape. Ta seule tâche est de REMPLIR UNE GRILLE D'ÉVALUATION PAR COMPÉTENCES : pour chacun des " + checkableRows.length + " critères listés plus bas, tu choisis EXACTEMENT UN des 4 paliers, en te basant strictement sur les descriptions officielles de chaque palier données ci-dessous — pas sur ton impression générale de la copie.")
  if (p.hybrid) {
    lines.push("")
    lines.push("## Évaluation HYBRIDE — tu ne remplis qu'une partie de la grille")
    lines.push("Cette grille est partagée avec l'enseignant : tu ne vois et ne remplis QUE les critères ci-dessous. Les autres critères (problématique et axes, qualité des analyses, justesse des interprétations) sont réservés à l'enseignant : ne les évalue pas, n'en parle pas, et ne les sanctionne dans aucun des critères que tu remplis.")
    lines.push("Aucun plan n'est fourni à l'élève dans cet exercice : c'est lui qui choisit sa problématique et ses axes. Tu ne les juges pas ; tu les REPÈRES seulement (voir la section « Plan de l'élève » plus bas), pour que l'enseignant n'ait pas à relire toute la copie.")
    lines.push("Le corrigé (s'il existe) est une PROPOSITION de lecture du texte, pas la seule lecture possible : une lecture différente mais défendable n'est pas un contresens.")
  }
  lines.push("")
  lines.push("## Quand tu relèves une erreur sur un procédé ou une figure")
  lines.push("Si, dans une justification, tu dis qu'un procédé littéraire est « mal identifié » ou « erroné », tu dois NOMMER le procédé correct et dire en une phrase pourquoi (sinon ton jugement est invérifiable). Cite le passage de la copie concerné.")
  lines.push("")
  lines.push("## Élève concerné")
  lines.push("Cette correction est anonymisée à dessein : ni le nom de l'élève, ni le nom du fichier ne te sont communiqués, et le fichier de la copie a été renommé pour ne porter aucune trace de son identité. Ne cherche jamais à deviner qui est l'élève.")
  lines.push("Copie à corriger (PDF) : " + String(p.copyPath || ""))
  lines.push("Type d'écriture : " + (writingMode === "manuscrit" ? "manuscrite" : "tapuscrite"))
  if (writingMode === "manuscrit") {
    lines.push("Sois prudent dans le déchiffrage : si un mot est illisible ou ambigu, ne devine pas silencieusement — signale-le dans les points de vigilance (voir plus bas), et mentionne-le aussi dans la justification du critère concerné s'il en affecte le jugement.")
    lines.push("")
    lines.push("## Lisibilité de la copie — règle à appliquer pendant ta lecture")
    lines.push("Distingue soigneusement deux choses :")
    lines.push("- une FAUTE de l'élève : les lettres sont nettement tracées mais le mot est mal écrit (ex. « anyeux » pour « ennuyeux »). Ce n'est PAS un problème de lisibilité, c'est de l'orthographe : tu le traites dans les critères de langue, jamais ici ;")
    lines.push("- une difficulté de DÉCHIFFRAGE : tu n'es pas sûr des lettres que l'élève a tracées.")
    lines.push("Chaque difficulté de déchiffrage est classée selon son incidence sur le SENS de la phrase :")
    lines.push("- [mineur] : un ou quelques mots incertains, mais le contexte ne laisse qu'une lecture plausible ; le sens de la phrase est sûr ;")
    lines.push("- [majeur] : l'incertitude laisse plusieurs sens possibles à la phrase, ou pourrait changer le palier d'un critère ;")
    lines.push("- [illisible] : mot, groupe de mots ou phrase que tu ne parviens pas à déchiffrer du tout.")
    lines.push("Chacune est un point de vigilance, au format : « - [lecture : mineur|majeur|illisible] page N : « ce que tu lis » → ta lecture retenue (et l'autre lecture possible s'il y en a une) ».")
    lines.push("Tu estimes enfin un pourcentage de lisibilité : la part des phrases de la copie dont tu comprends le sens avec certitude. Une phrase qui n'a que des difficultés [mineur] compte comme comprise ; une phrase touchée par une difficulté [majeur] ou [illisible] ne compte pas.")
  }
  lines.push("")
  var feedback = String(p.teacherFeedback || "").trim()
  if (feedback) {
    lines.push("## Relecture demandée par l'enseignant — À PRENDRE EN COMPTE EN PRIORITÉ")
    lines.push("Une première lecture de cette copie a déjà été faite. L'enseignant a examiné les points de vigilance qu'elle avait produits ; refais la correction complète de la copie en tenant compte de ses retours ci-dessous.")
    lines.push(feedback)
    lines.push("")
  }
  if (p.niveauClasse || p.bienveillance !== undefined || p.complements) {
    lines.push("## Contexte de la classe — à prendre en compte pour calibrer tes attentes")
    if (p.niveauClasse) lines.push("Niveau de classe : " + String(p.niveauClasse) + ".")
    if (String(p.niveauClasse) === "2nde" && p.planKind !== "lecture-analytique") {
      lines.push("Attentes de structure en 2nde : 2 axes et 2 sous-parties par axe sont attendus ; une 3e sous-partie est un plus, jamais une obligation (n'en pénalise pas l'absence).")
    }
    // Not for guided grids (Gabriel, 2026-10-15): there the barème alone sets
    // each criterion's weight and the agent must stay objective — a "lean
    // favorable when in doubt" instruction made borderline criteria flip
    // between runs (12/20 vs 10,5/20 on the same copy).
    // Same for the lecture analytique grid (2027-01-02: 14,5 to 17,5 on one
    // copy): its paliers follow from counts.
    if (p.bienveillance !== undefined && p.bienveillance !== "" && !p.guided && p.planKind !== "lecture-analytique") {
      lines.push("Niveau de bienveillance demandé : " + String(p.bienveillance) + "/10 (0 = très sévère, 10 = très bienveillant) — en cas de doute réel entre deux paliers adjacents pour un même critère, penche vers le palier le plus favorable à l'élève.")
    }
    if (p.complements) {
      lines.push("Complément propre à cette évaluation : " + String(p.complements))
    }
    lines.push("")
  }
  if (p.guided) {
    lines.push("## Exercice guidé — la problématique et le plan sont DONNÉS")
    lines.push("Dans cet exercice, le sujet fournit à l'élève la problématique, les deux axes et les sous-parties (avec leur argument). Tu n'évalues JAMAIS la qualité ni la pertinence de cette problématique, de ces axes ou de ces arguments : tu vérifies seulement que l'élève les REPREND (fidèlement, sans contresens). Respecte à la lettre les « Points de vigilance » de la grille à ce sujet.")
    lines.push("Objectivité : tu juges la copie par rapport aux attendus du devoir et aux descriptions de paliers, sans indulgence ni sévérité de principe. Si deux paliers adjacents te semblent possibles, choisis celui dont la description correspond au plus grand nombre de faits que tu as réellement observés, et ne signale une hésitation (DOUTE: oui) que s'il y a réellement égalité entre les deux.")
    if (p.tiersTemps) {
      lines.push("Aménagement : cet élève dispose d'un 1/3 temps. La sous-partie II-b n'est PAS exigée pour lui : ne sanctionne pas son absence, et considère que 3 paragraphes de développement suffisent pour le palier « Maîtrisé » du critère de construction.")
    } else {
      lines.push("Aménagement : cet élève ne dispose PAS d'un 1/3 temps ; les 4 paragraphes de développement (sous-parties I-a, I-b, II-a, II-b) sont exigés.")
    }
    if (p.guideMode === "axes-sous-parties" || p.guideMode === "axes") {
      lines.push("")
      lines.push("### Variante de l'exercice — ce que le sujet donne réellement à l'élève")
      if (p.guideMode === "axes-sous-parties") {
        lines.push("Dans CE devoir, le sujet donne les axes et les sous-parties (avec leur argument), mais PAS la problématique : l'élève l'a formulée lui-même. Partout où la grille ou ses points de vigilance parlent de « la problématique donnée », comprends « la problématique de l'élève ».")
        lines.push("- Tu juges la PERTINENCE de cette problématique par rapport aux axes donnés : appelle-t-elle bien à développer ces axes, sans les fusionner avec la réponse et sans entraîner vers la paraphrase ? Consigne ton verdict (pertinente / discutable / à côté) en une phrase dans la section « Points de vigilance » et dans la justification du critère d'introduction ; il ne modifie le palier que si la problématique est absente ou clairement hors sujet.")
        lines.push("- Les axes et les sous-parties restent donnés : tu ne les juges toujours pas, tu vérifies seulement leur reprise.")
      } else {
        lines.push("Dans CE devoir, le sujet donne SEULEMENT les axes : la problématique ET les sous-parties (avec leur argument) ont été formulées par l'élève. Partout où la grille ou ses points de vigilance parlent de « la problématique donnée » ou des « sous-parties / arguments donnés », comprends « celles de l'élève ».")
        lines.push("- Tu juges la PERTINENCE de la problématique de l'élève par rapport aux axes donnés, et celle de ses sous-parties par rapport à l'axe dont elles dépendent (une sous-partie doit démontrer l'argument de son axe). Consigne ces verdicts (pertinente / discutable / à côté) en une phrase chacun dans la section « Points de vigilance » et dans la justification des critères concernés (introduction, développement) ; ils ne modifient le palier que si l'élément est absent ou clairement hors sujet.")
        lines.push("- Les axes restent donnés : tu ne les juges pas, tu vérifies seulement leur reprise.")
      }
      lines.push("- Pour le reste (présence des parties, nombre de paragraphes, orthographe, etc.), applique la grille telle quelle.")
    }
    lines.push("")
  }
  var exercises = Array.isArray(p.exercises) ? p.exercises : []
  if (exercises.length >= 2) {
    lines.push("## Copie à " + exercises.length + " exercices — repère-les AVANT de juger")
    lines.push("Cette épreuve compte " + exercises.length + " exercices : " + exercises.join(" puis ") + ". La copie les contient tous, dans l'ordre que l'élève a choisi (pas forcément celui du sujet), avec ou sans titre pour les annoncer.")
    lines.push("- Commence par repérer où chaque exercice commence et finit dans la copie (pages et premiers mots). Indique ce repérage en PREMIÈRE ligne des points de vigilance, au format : « - Repérage : " + exercises.map(function(e) { return e + " p. N à N" }).join(" ; ") + " ».")
    lines.push("- La grille est divisée en sections « Exercice 1 », « Exercice 2 »… : chaque critère se juge UNIQUEMENT sur la partie de la copie qui correspond à son exercice. Ne sanctionne jamais un exercice pour un défaut de l'autre.")
    lines.push("- Les critères de langue (orthographe, syntaxe et style, niveau de langue) figurent dans CHAQUE section, avec le même texte : juge-les séparément sur chaque exercice, et donne-les dans l'ordre de la grille (ceux de l'exercice 1 d'abord, puis ceux de l'exercice 2).")
    lines.push("- Un exercice absent de la copie, ou à peine commencé (quelques lignes), donne « Non maîtrisé » à tous les critères de sa section, avec la justification « exercice absent » ou « exercice à peine commencé » ; signale-le aussi dans les points de vigilance.")
    lines.push("- Si tu ne parviens pas à séparer les deux exercices avec certitude, signale-le en point de vigilance et explique la séparation que tu as retenue.")
    lines.push("")
  }
  lines.push("## Fichiers de référence")
  lines.push("- Sujet (PDF) : " + String(p.sujetPath || ""))
  if (p.corrigePath) {
    lines.push("- Corrigé (PDF) : " + String(p.corrigePath))
  } else {
    lines.push("- Corrigé : aucun fourni pour cette évaluation — base-toi uniquement sur le sujet pour évaluer la copie.")
  }
  lines.push("")
  lines.push("## Grille à remplir — " + checkableRows.length + " critères, avec la description officielle de chaque palier")
  lines.push(String(p.gridRubricText || ""))
  lines.push("")
  lines.push("## Format de réponse strict — réponds UNIQUEMENT avec ce format, rien d'autre avant ou après")
  if (writingMode === "manuscrit") {
    lines.push("Tout d'abord, une ligne seule donnant le pourcentage de lisibilité (voir la règle plus haut) :")
    lines.push("")
    lines.push("LISIBILITE: <nombre entier de 0 à 100>%")
    lines.push("")
  }
  lines.push((writingMode === "manuscrit" ? "Ensuite" : "D'abord") + ", une section de points de vigilance (doutes de lecture, passages illisibles ou ambigus — PAS un résumé de ton jugement, seulement ce qui mériterait une vérification directe de la copie par l'enseignant) :")
  lines.push("")
  lines.push("## Points de vigilance")
  lines.push("- <un point par ligne, commençant par \"- \", synthétique>")
  lines.push("(ou, si aucune remarque : écris exactement RAS)")
  lines.push("")
  if (p.extractPlan && p.planKind === "essai") {
    lines.push("Ensuite, le plan de l'essai" + (exercises.length >= 2 ? " (de l'essai SEULEMENT, pas de la contraction)" : "") + ", tel que l'élève l'a écrit, SANS aucun jugement, correction ni reformulation de ta part. Relève-le AVANT de juger les critères, puis appuie-toi sur ce plan pour les juger :")
    lines.push("")
    lines.push("## Plan de l'élève")
    lines.push("Problématique : <la problématique formulée en introduction, recopiée ; ou (absente)>")
    lines.push("I – <idée directrice de la partie I>")
    lines.push("  a) <argument du paragraphe> — <exemple ou référence clé (œuvre intégrale, autre texte, culture personnelle)>")
    lines.push("  b) <idem>")
    lines.push("II – <idée directrice de la partie II>")
    lines.push("  a) ...")
    lines.push("Réponse en conclusion : <la réponse apportée à la question, en une phrase ; ou (absente)>")
    lines.push("(Autant de parties et de paragraphes que la copie en compte — 2 ou 3 parties, ou moins si la copie est incomplète. Une ligne par paragraphe, brève. Si un élément est introuvable, écris « (non repéré) ». N'invente rien.)")
    lines.push("")
  } else if (p.extractPlan && p.planKind === "dissertation") {
    lines.push("Ensuite, le plan de la dissertation, tel que l'élève l'a écrit, SANS aucun jugement, correction ni reformulation de ta part. Relève-le AVANT de juger les critères, puis appuie-toi sur ce plan pour les juger :")
    lines.push("")
    lines.push("## Plan de l'élève")
    lines.push("Problématique : <la problématique formulée en introduction, recopiée ; ou (absente)>")
    lines.push("I – <idée directrice de l'axe I>")
    lines.push("  a) <argument de la sous-partie> — <passage de l'œuvre ou citation clé>")
    lines.push("  b) <idem>")
    lines.push("II – <idée directrice de l'axe II>")
    lines.push("  a) ...")
    lines.push("Réponse en conclusion : <la réponse apportée à la problématique, en une phrase ; ou (absente)>")
    lines.push("(Autant d'axes et de sous-parties que la copie en compte, ou moins si la copie est incomplète ; ne compte pas les paragraphes de synthèse comme des sous-parties. Une ligne par sous-partie, brève. Si un élément est introuvable, écris « (non repéré) ». N'invente rien.)")
    lines.push("")
  } else if (p.extractPlan && p.planKind === "commentaire") {
    lines.push("Ensuite, le plan du commentaire, tel que l'élève l'a écrit, SANS aucun jugement, correction ni reformulation de ta part. Relève-le AVANT de juger les critères, puis appuie-toi sur ce plan pour les juger (en particulier pour compter les sous-parties rédigées, voir le critère de la progression) :")
    lines.push("")
    lines.push("## Plan de l'élève")
    lines.push("Problématique : <la question posée en introduction, recopiée ; ou (absente)>")
    lines.push("I – <argument de l'axe I>")
    lines.push("  a) <argument de la sous-partie> — <procédé littéraire analysé et citation clé>")
    lines.push("  b) <idem>")
    lines.push("II – <argument de l'axe II>")
    lines.push("  a) ...")
    lines.push("Réponse en conclusion : <la réponse apportée à la problématique, en une phrase ; ou (absente)>")
    lines.push("Sous-parties rédigées : <nombre>")
    lines.push("(Autant d'axes et de sous-parties que la copie en compte, ou moins si la copie est incomplète ; ne compte pas les paragraphes de synthèse comme des sous-parties. Un axe rédigé d'un seul bloc compte pour UNE sous-partie : relève alors ses remarques successives sur une seule ligne, sans les présenter comme des sous-parties. Si le développement suit l'ordre du texte sans axes distincts, écris-le sur la ligne de l'axe : « (développement linéaire) » ; si chaque axe porte sur un passage successif de l'extrait, ajoute « (plan par zones du texte) » ; si les axes ou sous-parties sont des catégories de procédés (« les figures de style », « le lexique »), ajoute « (plan par procédés) ». Une ligne par sous-partie, brève. Si un élément est introuvable, écris « (non repéré) ». N'invente rien.)")
    lines.push("")
  } else if (p.extractPlan && p.planKind === "lecture-analytique") {
    lines.push("Ensuite, le relevé numéroté des procédés analysés par l'élève (sur sa copie et, s'il l'a rendue, sur la feuille du texte annotée), SANS corriger ni compléter ce qu'écrit l'élève. Établis-le AVANT de juger les critères. Les quatre comptes qui le suivent appliquent les règles de la grille : fais-les procédé par procédé, puis déduis-en les paliers ; un palier ne doit jamais contredire ces comptes :")
    lines.push("")
    lines.push("## Plan de l'élève")
    lines.push("1. l. <ligne(s) indiquées par l'élève, ou (sans référence)> — « <mots cités> » — <procédé tel que l'élève le nomme, ou (non nommé) suivi de son explication> → <effet indiqué, ou (sans effet)>")
    lines.push("2. ...")
    lines.push("Nombre total de procédés : <nombre>")
    lines.push("Procédés imprécis ou faux : <nombre> (n° ...)")
    lines.push("Effets précis : <nombre> (n° ...)")
    lines.push("Procédés aboutis : <nombre> (n° ...)")
    lines.push("Passages de l'extrait non traités : <lignes, ou aucun>")
    lines.push("Découpage en mouvements : <tel que l'élève le propose, ou (absent)>")
    lines.push("(Garde exactement le titre « ## Plan de l'élève », même s'il s'agit ici d'un relevé. Une ligne par procédé, brève, dans l'ordre de la copie. Ajoute « [texte annoté] » à la fin de la ligne si le procédé ne figure que sur la feuille du texte. N'invente rien.)")
    lines.push("")
  } else if (p.extractPlan) {
    lines.push("Ensuite, le plan de la copie, tel que l'élève l'a écrit, SANS aucun jugement, correction ni reformulation de ta part. Relève-le AVANT de juger les critères, puis appuie-toi sur ce plan pour les juger :")
    lines.push("")
    lines.push("## Plan de l'élève")
    lines.push("Problématique : <la question posée en introduction, recopiée ; ou (absente)>")
    lines.push("I – <argument de l'axe I>")
    lines.push("  a) <argument de la sous-partie> — <procédé littéraire analysé, ou élément de réponse / citation clé>")
    lines.push("  b) <idem>")
    lines.push("II – <argument de l'axe II>")
    lines.push("  a) ...")
    lines.push("(Autant d'axes et de sous-parties que la copie en compte — 2 ou 3 axes, ou moins si la copie est incomplète. Une ligne par sous-partie, brève. Si un élément est introuvable, écris « (non repéré) ». N'invente rien.)")
    lines.push("")
  }
  lines.push("Puis, un bloc de 3 lignes par critère, DANS L'ORDRE où les critères sont listés ci-dessus, séparés par une ligne vide :")
  lines.push("")
  lines.push("CRITERE: <texte exact du critère>")
  lines.push("PALIER: <" + "Non maîtrisé|Insuffisamment maîtrisé|En cours de maîtrise|Maîtrisé" + ">")
  if (p.guided) lines.push("DOUTE: <oui|non — « oui » UNIQUEMENT si la copie tombe vraiment à égalité entre deux paliers adjacents, au point qu'un autre correcteur pourrait raisonnablement choisir l'autre palier ; sois très sélectif (en règle générale 0 à 2 critères par copie) ; si une description de palier s'applique clairement, réponds « non », même si tu as pesé le pour et le contre>")
  lines.push("JUSTIFICATION: <2 à 4 phrases maximum, avec citation exacte de la copie si pertinent>")
  lines.push("")
  if (p.guided) {
    lines.push("Enfin, APRÈS le dernier critère, un dernier bloc sur la conclusion (qui n'est pas exigée dans cet exercice — voir le « Bonus » de la grille) :")
    lines.push("")
    lines.push("CONCLUSION: <absente|présente>")
    lines.push("LIGNE: <si présente : une seule phrase factuelle sur sa composition (synthèse des axes ? réponse à la problématique donnée ?) et la justesse de son contenu ; si absente : RAS>")
    lines.push("")
  }
  if (p.webCheck) {
    lines.push("## Vérification des références citées par l'élève")
    lines.push("Tu disposes d'un outil de recherche web (WebSearch), à utiliser UNIQUEMENT pour vérifier les œuvres que l'élève cite en dehors de l'œuvre intégrale et des textes présents dans le sujet ou le corrigé : livre, film, série, auteur, événement que tu ne connais pas avec certitude.")
    lines.push("- Tu vérifies que l'œuvre existe, que l'auteur et la date sont justes, et que ce que l'élève en dit correspond à son contenu.")
    lines.push("- Une œuvre introuvable, mal attribuée ou dont le contenu est déformé est une erreur sur une référence : applique la règle des erreurs du critère concerné, et signale-la dans « Points de vigilance » avec ce que tu as trouvé.")
    lines.push("- Si la recherche ne permet pas de trancher, signale-le dans « Points de vigilance » et ne sanctionne pas.")
    lines.push("- Ne recherche JAMAIS un élément de la copie qui pourrait identifier l'élève ; ne recopie dans tes recherches que le titre et l'auteur de l'œuvre.")
    lines.push("")
  }
  lines.push("## Consignes techniques")
  lines.push("- Ne lis aucun fichier en dehors de ceux listés ci-dessus (sujet, corrigé, copie de l'élève)" + (p.webCheck ? " ; le web ne sert qu'à la vérification des références décrite plus haut." : "."))
  lines.push("- N'écris aucun fichier. Réponds uniquement sur la sortie standard, dans le format ci-dessus.")
  lines.push("- Ne pose aucune question : personne ne peut te répondre dans l'immédiat.")
  return lines.join("\n")
}

// Parses buildFillGridPrompt's output back into { log, checks, justifications }
// — checks/justifications keyed by the row's index in the FULL rows array
// (including non-checkable header rows), matching CompetencyGrids' own
// row numbering (see StudentCorrection.competencyChecks). Tolerant: a
// missing or unparseable block just leaves that row unset rather than
// failing the whole parse, same posture as the rest of this codebase's
// parsing (CorrectionPromptBuilder.parseGrades, Files.js...).
function parseFilledGrid(text, rows) {
  var t = String(text || "")
  var logMatch = t.match(/##\s*Points de vigilance\s*\n([\s\S]*?)(?=\n##|\nCRITERE:|$)/i)
  var log = logMatch ? logMatch[1].trim() : ""

  var checkableRows = (rows || []).map(function(r, idx) { return { row: r, idx: idx } }).filter(function(x) { return x.row.checkable })
  var blocks = t.split(/\n(?=CRITERE:|CONCLUSION:)/)
  var byCriterionText = {}
  blocks.forEach(function(b) {
    var critM = b.match(/CRITERE:\s*(.+)/)
    var palM = b.match(/PALIER:\s*(.+)/)
    var doubtM = b.match(/DOUTE:\s*(\S+)/i)
    var justM = b.match(/JUSTIFICATION:\s*([\s\S]*?)(?=\nCRITERE:|\nCONCLUSION:|$)/)
    if (!critM || !palM) return
    // A list per text: a grid may repeat a criterion text ("Contraction et
    // essai": the language criteria of each exercise), matched in order.
    var key = critM[1].trim()
    if (!byCriterionText[key]) byCriterionText[key] = []
    byCriterionText[key].push({
      palier: palM[1].trim(),
      justification: justM ? justM[1].trim() : "",
      doubt: doubtM ? /^oui/i.test(doubtM[1]) : false
    })
  })

  var columnNames = ["non maîtrisé", "insuffisamment maîtrisé", "en cours de maîtrise", "maîtrisé"]
  var checks = {}
  var justifications = {}
  var doubts = {}
  checkableRows.forEach(function(x) {
    var list = byCriterionText[x.row.text]
    var entry = list && list.length ? list.shift() : null
    if (!entry) return
    var colIdx = columnNames.indexOf(String(entry.palier).toLowerCase())
    if (colIdx !== -1) checks[x.idx] = colIdx
    if (entry.justification) justifications[x.idx] = entry.justification
    if (entry.doubt) doubts[x.idx] = true
  })

  var conclMatch = t.match(/CONCLUSION:\s*(.+)/i)
  var ligneMatch = t.match(/LIGNE:\s*([\s\S]*?)(?=\n\s*\n|\nCRITERE:|$)/i)
  var conclusionPresent = conclMatch ? /pr[ée]sente/i.test(conclMatch[1]) : false
  var conclusionLine = ligneMatch ? ligneMatch[1].trim() : ""
  if (!conclusionPresent || conclusionLine.toUpperCase() === "RAS") conclusionLine = ""

  // Hybrid grids only: the student's plan as extracted by the agent.
  var planMatch = t.match(/##\s*Plan de l['’]élève\s*\n([\s\S]*?)(?=\n##\s|\nCRITERE:|$)/i)
  var plan = planMatch ? planMatch[1].trim() : ""

  // Manuscrit only: "LISIBILITE: 87%" — -1 when absent (tapuscrit, or an
  // agent that skipped the line).
  var lisM = t.match(/LISIBILIT[EÉ]\s*:\s*(\d{1,3})\s*%?/i)
  var lisibilitePct = lisM ? Math.max(0, Math.min(100, parseInt(lisM[1], 10))) : -1

  return { log: log, checks: checks, justifications: justifications, conclusion: conclusionLine, doubts: doubts, plan: plan, lisibilitePct: lisibilitePct }
}

// Texte envoyé à l'agent quand l'enseignant relance la lecture depuis le Log
// (Gabriel, 2026-12-13). items = parseLogItems(log) ; states = logItemStates.
// Valider = l'interprétation de l'agent est juste ; Ignorer = l'entrée n'est
// pas transmise du tout ; Commenter = l'explication de l'enseignant prime.
// Les entrées non traitées ne sont pas transmises non plus : l'agent les
// revoit librement. "" si rien à transmettre.
function buildTeacherFeedback(items, states) {
  var validated = []
  var commented = []
  for (var i = 0; i < (items || []).length; i++) {
    var st = (states || {})[String(i)]
    if (!st) continue
    if (st.status === "validated") validated.push("- « " + items[i] + " »")
    else if (st.status === "commented" && String(st.comment || "").trim() !== "")
      commented.push("- Ton point : « " + items[i] + " »\n  Correction de l'enseignant : « " + String(st.comment).trim() + " »")
  }
  var out = []
  if (validated.length > 0) {
    out.push("Points CONFIRMÉS par l'enseignant — ta lecture était juste : tiens-la pour acquise et ne les signale plus dans les points de vigilance.")
    out = out.concat(validated)
  }
  if (commented.length > 0) {
    if (out.length > 0) out.push("")
    out.push("Points CORRIGÉS par l'enseignant — son explication PRIME sur ta lecture : applique-la partout où elle compte (lecture du passage, paliers, justifications) et ne signale plus ces points, sauf nouveau doute réel.")
    out = out.concat(commented)
  }
  return out.join("\n")
}

// The note range used to be a third agent call here (buildNoteRangePrompt/
// parseNoteRange) — removed 2026-09-27 in favor of
// CompetencyGrids.computeWeightedNote(), a deterministic calculation from
// the filled grid + Gabriel's own per-criterion weights. See
// [[gh-corrections-plugin]].
