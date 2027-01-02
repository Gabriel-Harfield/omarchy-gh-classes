// Grille templates for the "Eval. Compétences" tab: hardcoded, versioned in
// code rather than user-editable in the app — Gabriel pastes a new grid's
// content into a conversation with Claude and it gets added here as a new
// entry in GRIDS, same spirit as PromptBuilder.js's hardcoded prompts.
//
// Each grid's `rows` is parsed from a small markdown-like outline: "# " and
// "## " lines (deeper levels also supported). A row is a checkbox row
// ("checkable") unless the very next line is one level deeper — i.e. a
// heading that has sub-items becomes a plain section header spanning the
// full table width, and only its children get checkboxes. This mirrors
// Gabriel's own convention ("les titres # possédant un sous-titre ## ne
// posséderont pas de cases à cocher").
//
// Per-student answers are stored as
// { [grid.id]: { checks: { [rowIndex]: colIndex }, appreciation, note } } on
// the Student object (see Store.js) — rowIndex is the row's position in this
// parsed array, so reordering/inserting rows in an existing grid here would
// silently reshuffle already-recorded answers. Only ever append rows to an
// existing grid, or ship a new grid id for a reworked version.

.pragma library

var COLUMNS = ["Non maîtrisé", "Insuffisamment maîtrisé", "En cours de maîtrise", "Maîtrisé"]

// Extended (Gabriel, 2026-09-27) to also capture, for each heading, an
// optional set of 4 palier descriptions ("- Non maîtrisé : ...", one per
// COLUMNS entry, case-insensitive) and an optional "*Point de vigilance* :
// ..." free-text note — both written directly under the heading they
// qualify, before the next heading. These come from a document Gabriel
// writes per grid (the AI correction agent's per-criterion rubric — see
// [[gh-corrections-plugin]]) rather than being hand-typed here; a grid
// built the old way (headings only, no bullets) still parses fine, with
// paliers left null and vigilance left "".
function parseGridMarkdown(text) {
  var lines = String(text || "").split("\n")
  var raw = []
  var palierNames = ["non maîtrisé", "insuffisamment maîtrisé", "en cours de maîtrise", "maîtrisé"]
  for (var i = 0; i < lines.length; i++) {
    var headingMatch = lines[i].match(/^(#{1,6})\s+(.*\S)\s*$/)
    if (headingMatch) {
      raw.push({ level: headingMatch[1].length, text: headingMatch[2], paliers: null, vigilance: "", bonus: "" })
      continue
    }
    if (raw.length === 0) continue
    var current = raw[raw.length - 1]
    var palierMatch = lines[i].match(/^-\s*(Non maîtrisé|Insuffisamment maîtrisé|En cours de maîtrise|Maîtrisé)\s*:\s*(.*\S)\s*$/i)
    if (palierMatch) {
      if (!current.paliers) current.paliers = ["", "", "", ""]
      var colIdx = palierNames.indexOf(palierMatch[1].toLowerCase())
      if (colIdx !== -1) current.paliers[colIdx] = palierMatch[2].trim()
      continue
    }
    // Accepts both "*Point de vigilance* : texte" (COMMENTAIRE_FORMATIF_MD's
    // own convention, label bolded) and "_Point de vigilance : texte_"
    // (Gabriel's own convention in introduction.md, whole line italicized) —
    // rather than force one convention on him, 2026-10-01. The trailing
    // marker (if any) ends up captured as part of the text since it's \S
    // too; stripped explicitly afterward.
    var bonusMatch = lines[i].match(/^[_*]?Bonus[_*]?\s*:\s*(.*\S)\s*$/i)
    if (bonusMatch) {
      var bText = bonusMatch[1].trim().replace(/[_*]$/, "").trim()
      current.bonus = (current.bonus ? current.bonus + " " : "") + bText
      continue
    }
    var vigilanceMatch = lines[i].match(/^[_*]?Point de vigilance[_*]?\s*:\s*(.*\S)\s*$/i)
    if (vigilanceMatch) {
      var vText = vigilanceMatch[1].trim().replace(/[_*]$/, "").trim()
      current.vigilance = (current.vigilance ? current.vigilance + " " : "") + vText
    }
  }
  var rows = []
  for (var j = 0; j < raw.length; j++) {
    var hasChild = (j + 1 < raw.length) && (raw[j + 1].level > raw[j].level)
    rows.push({
      level: raw[j].level, text: raw[j].text, checkable: !hasChild,
      paliers: raw[j].paliers, vigilance: raw[j].vigilance, bonus: raw[j].bonus
    })
  }
  return rows
}

// Hybrid grids (Gabriel, 2026-10-23): each checkable row is owned by the
// "agent" (filled from the copy) or the "teacher" (left blank for Gabriel).
function ownerOf(row) {
  return row && row.owner === "teacher" ? "teacher" : "agent"
}

// True if the section opened by the header at rows[headerIdx] contains at
// least one agent-owned checkable row (before the next header of the same
// or a shallower level).
function sectionHasAgentRow(grid, headerIdx) {
  var level = grid.rows[headerIdx].level
  for (var i = headerIdx + 1; i < grid.rows.length; i++) {
    var r = grid.rows[i]
    if (!r.checkable && r.level <= level) break
    if (r.checkable && ownerOf(r) === "agent") return true
  }
  return false
}

// Every checkable row of a grid has a palier ticked — a hybrid copy has no
// note (and shows "à compléter") until the teacher's rows are filled too.
function isGridComplete(grid, checks) {
  if (!grid) return false
  checks = checks || {}
  for (var i = 0; i < grid.rows.length; i++) {
    if (!grid.rows[i].checkable) continue
    var v = checks[i]
    if (v === undefined || v === null || PALIER_FRACTIONS[v] === undefined) return false
  }
  return true
}

// Formats a grid's checkable rows + their 4 palier descriptions + any
// vigilance note into the text block the correction agent reads to fill
// the grid (see CompetencyPromptBuilder.buildFillGridPrompt) — centralized
// here so that builder never has to know this parsing/formatting detail,
// and a grid with no paliers written yet (old-style, headings only) simply
// produces an empty string rather than a broken prompt section.
function buildGridRubricText(grid) {
  if (!grid) return ""
  var hasAnyPaliers = grid.rows.some(function(row) { return row.checkable && row.paliers })
  if (!hasAnyPaliers) return ""
  var lines = []
  grid.rows.forEach(function(row, idx) {
    if (!row.checkable) {
      // Hybrid grid: a section whose criteria are all the teacher's is left
      // out of what the agent reads.
      if (grid.hybrid && !sectionHasAgentRow(grid, idx)) return
      lines.push("# " + row.text)
      lines.push("")
      return
    }
    if (row.owner === "teacher") return
    if (!row.paliers) return
    lines.push("## " + row.text)
    lines.push("")
    for (var i = 0; i < COLUMNS.length; i++) {
      lines.push("- " + COLUMNS[i] + " : " + (row.paliers[i] || "(non précisé)"))
    }
    if (row.vigilance) {
      lines.push("")
      lines.push("*Point de vigilance* : " + row.vigilance)
    }
    if (row.bonus) {
      lines.push("")
      lines.push("*Bonus* : " + row.bonus)
    }
    lines.push("")
  })
  return lines.join("\n").trim()
}

// The official (État/Éducation nationale) EAF competency list — kept as-is
// for the real bac correction at year's end. Gabriel finds it too vague for
// formative evaluations day to day (see COMMENTAIRE_FORMATIF_MD below,
// his own reworked version for that use).
var COMMENTAIRE_EAF_MD = [
  "# Aptitude à comprendre, à analyser et à interpréter un texte littéraire",
  "## Aptitude à comprendre un texte littéraire",
  "## Aptitude à analyser et à interpréter un texte littéraire",
  "# Aptitude à mobiliser une culture littéraire fondée sur les travaux conduits en cours de français, sur des connaissances et des lectures personnelles",
  "# Aptitude à construire une réflexion en prenant appui sur un texte et à la rendre intelligible",
  "# Maîtrise de la langue et de l'expression à l'écrit",
  "## Aptitude à respecter les normes orthographiques et syntaxiques",
  "## Aptitude à utiliser une langue correcte et adaptée"
].join("\n")

// Gabriel's own, more precise rewrite for day-to-day formative grading
// (2026-09-26) — a handful of obvious typos in his pasted text corrected
// in transcription (réflexionen→réflexion en, prennant→prenant,
// correctment→correctement, orthographiaques→orthographiques, son→sont,
// un annonce→une annonce), wording otherwise kept exactly as given since
// this prints verbatim on documents handed to students. The 4 palier
// descriptions per criterion (2026-09-27, written after real calibration
// testing on TP 1SCHA Sujet A — see [[gh-corrections-plugin]]) are what
// the AI correction agent reads to fill this grid on its own; kept here,
// verbatim including Gabriel's own minor typos in THAT text (pargraphe,
// illutrant, avencer, remplies...) since those don't affect the agent and
// this is the single source of truth he keeps editing directly.
var COMMENTAIRE_FORMATIF_MD = `# Aptitude à comprendre un texte littéraire.

- Non maîtrisé : Le sens du texte n'est pas compris : la copie commet des contresens nombreux et graves, ou se contente de généralités sans rapport avec le texte.
- Insuffisamment maîtrisé : Le sens du texte n'est que partiellement compris : la copie commet un contresens majeur ou des erreurs de lecture répétées.
- En cours de maîtrise : Le sens littéral du texte est compris, sans contresens majeur, mais une erreur de lecture isolée subsiste, ou bien les principaux enjeux du texte (ce qu'il dit au-delà de ce qu'il raconte) ne sont que partiellement perçus.
- Maîtrisé : Le texte est parfaitement compris, tant dans son sens littéral que dans ses enjeux, sans erreur de lecture.

*Point de vigilance* : Ce critère juge la JUSTESSE de la lecture du texte, dans son sens littéral comme dans ses enjeux. Il POSSÈDE les contresens et les erreurs de lecture (ce que le texte dit ou ne dit pas, ce que fait ou ne fait pas un personnage, qui parle, le sens d'un mot expliqué en note) : ils sont signalés ici et nulle part ailleurs ; une analyse ou une interprétation fondée sur un contresens n'est donc pas sanctionnée une seconde fois dans les critères des analyses et des interprétations. Règle pour les erreurs : une erreur isolée empêche « Maîtrisé » ; un contresens majeur ou des erreurs répétées limitent le palier à « Insuffisamment maîtrisé » au plus ; « Non maîtrisé » est réservé aux copies dont la lecture est fausse dans l'ensemble. Le corrigé est une PROPOSITION de lecture et liste les contresens à relever : une lecture différente mais défendable par le texte n'est jamais un contresens. Les enjeux se mesurent à ce que la copie perçoit du texte dans l'ensemble du devoir, pas à la reprise des idées du corrigé. Si la copie est très incomplète (voir le critère de la progression), elle ne permet pas d'établir que les enjeux du texte sont perçus : le palier ne dépasse pas « En cours de maîtrise ».

# Aptitude à analyser et à interpréter un texte littéraire.

## La problématique et les axes proposés permettent d'engager une véritable réflexion sur le sens du texte.

- Non maîtrisé : Il n'y a aucune forme d'interrogation, exprimée dans l'introduction, conduisant l'analyse du texte. (Une interrogation indirecte, comme « nous verrons en quoi… », est bien une interrogation.)
- Insuffisamment maîtrisé : L'interrogation proposée en introduction n'est pas encore une problématique, mais un simple projet de lecture : on ne distingue aucune opposition dans la question (par exemple : « en quoi ce texte est-il comique ? » = projet de lecture ; « en quoi ce texte, tout en nous faisant rire, développe-t-il une réflexion des plus sérieuses ? » = problématique, car on oppose le « rire » et le « sérieux »).
- En cours de maîtrise : L'interrogation proposée en introduction est bien une problématique, mais celle-ci n'est pas encore tout à fait cohérente avec les axes proposés par la suite (pour rappel : les axes sont censés être une réponse possible ou partielle à la problématique).
- Maîtrisé : L'interrogation proposée en introduction est bien une problématique ; celle-ci est tout à fait cohérente aussi bien vis-à-vis du texte analysé que vis-à-vis des axes proposés.

*Point de vigilance* : Une simple opposition d'idées (sentiment / raison ; rire / sérieux ; comique / tragique, etc.) est considérée comme une problématique valide si celle-ci est cohérente avec le plan et le texte analysé. Ce critère POSSÈDE la problématique : sa PRÉSENCE comme sa QUALITÉ, et sa cohérence avec les axes ; elles ne sont jugées nulle part ailleurs (ni dans le critère de l'introduction, ni dans celui de la conclusion). Si le développement ne distingue aucun axe (par exemple, un relevé qui suit l'ordre du texte), la cohérence entre la problématique et les axes ne peut pas être établie : le palier ne dépasse pas « En cours de maîtrise ». Lorsque le sujet donne des pistes d'axe (voie technologique), ces pistes sont facultatives : l'élève peut les reprendre, mot pour mot ou reformulées, ou construire son propre plan, sans jamais être sanctionné pour ce choix. La problématique reste alors celle de l'élève et se juge de la même façon : une question qui se contente de juxtaposer les deux pistes, sans opposition, est un projet de lecture. L'organisation des axes entre eux (progression, nombre d'axes et de sous-parties) relève du critère de la progression.

## Les analyses proposées sont précises et s'appuient sur un vocabulaire littéraire précis.

- Non maîtrisé : Aucune analyse n'est proposée : la copie ne cite pas le texte, ou bien elle le cite sans jamais analyser ses procédés (figures de style, lexique, valeur des temps, ponctuation, focalisation, versification, énonciation, etc.). Le développement n'est alors qu'une paraphrase du texte.
- Insuffisamment maîtrisé : Quelques procédés sont analysés, mais les analyses restent rares, ou souvent fausses (procédés mal identifiés), ou se bornent à nommer le procédé sans décrire son fonctionnement dans la citation ; la paraphrase domine encore le développement.
- En cours de maîtrise : La plupart des paragraphes proposent des citations analysées avec des procédés correctement identifiés, mais le développement reste irrégulier : certaines analyses sont imprécises, quelques procédés sont mal identifiés, ou certains paragraphes retombent dans la paraphrase.
- Maîtrisé : Les citations sont analysées avec justesse et précision, par des procédés correctement nommés dont le fonctionnement est décrit ; elles illustrent parfaitement l'argument du paragraphe dans lequel elles se trouvent.

*Point de vigilance* : Ce critère juge la PRÉCISION et la JUSTESSE des analyses de procédés. Frontière avec le critère suivant : l'ANALYSE est tout ce qui explique le procédé lui-même, de son nom à son fonctionnement dans la citation (ce qui est comparé à quoi, ce qui est répété, accumulé ou opposé, quel mot est mis en relief, quel temps est employé, qui voit ou qui parle) ; l'INTERPRÉTATION est tout ce qui donne un sens à ce procédé et le rattache à la thèse de la copie, c'est-à-dire à la réponse à la problématique. Une même phrase peut contenir les deux : chaque partie est jugée par son critère, et une analyse juste suivie d'une interprétation faible n'est pas sanctionnée ici. Les outils d'analyse dépendent du genre du texte : versification (mètre, rythme, rimes, enjambement, rejet, coupe) pour un poème ; double énonciation, didascalies, échange des répliques pour le théâtre ; focalisation, discours rapporté, temps du récit pour un récit ; tous comptent comme des analyses. Ce critère POSSÈDE aussi la justesse du vocabulaire technique : un procédé mal nommé, ou décrit sans son terme technique, relève d'ici, jamais du critère du niveau de langue. Il POSSÈDE la paraphrase (redire le texte avec d'autres mots, sans en analyser les procédés) : elle est signalée ici et nulle part ailleurs. Un procédé mal identifié est une erreur : l'agent nomme le procédé correct et explique en une phrase pourquoi. En revanche, un procédé dont le fonctionnement est bien décrit sans être nommé est une analyse imprécise, mais pas fausse : elle compte comme une analyse. Une citation trop longue (une ou plusieurs phrases entières recopiées) dont aucun mot précis n'est ensuite analysé est une analyse imprécise : l'élève doit citer le ou les mots sur lesquels porte son analyse. Un champ lexical suppose au moins trois mots de même thème, et se nomme par son thème (le « champ lexical du combat », pas un « champ lexical péjoratif »). Une citation doit être suivie de sa référence aux lignes : cette règle relève du critère de mise en page, et n'est pas jugée ici. Le corrigé précise les étiquettes à accepter pour les passages délicats : l'agent s'y réfère. Une analyse fondée sur un contresens relève du critère de compréhension, et n'est pas sanctionnée ici. L'absence totale d'analyse dans UN paragraphe précis n'est PAS jugée ici : elle relève du critère des paragraphes. Exception admise : une copie qui ne propose AUCUNE analyse dans tout le devoir est « Non maîtrisé » ici, et cette absence est aussi relevée dans le critère des paragraphes ; ce n'est pas une double sanction interdite, car il n'y a alors aucune analyse à juger. Autre exception admise : si la copie est très incomplète (voir le critère de la progression), elle ne fournit pas assez d'analyses pour établir leur maîtrise : le palier ne dépasse pas « Insuffisamment maîtrisé », quelle que soit la justesse des analyses proposées.

## Les interprétations proposées permettent de faire avancer la réflexion engagée par la problématique.

- Non maîtrisé : Aucune interprétation des citations et analyses n'est proposée dans l'ensemble de la copie ; le développement n'est alors, au mieux, qu'un simple relevé de procédés.
- Insuffisamment maîtrisé : L'élève tente des interprétations des éléments cités et analysés, mais celles-ci restent trop superficielles, répètent toujours le même constat, ou s'éloignent du texte (généralités, hors-sujet), sans faire avancer la réflexion engagée par la problématique.
- En cours de maîtrise : L'élève propose des interprétations pertinentes pour les éléments cités et analysés, mais celles-ci peuvent être encore approfondies afin de mieux faire avancer la thèse de la copie, c'est-à-dire sa réponse à la question problématique posée en introduction.
- Maîtrisé : L'élève propose des interprétations justes, pertinentes et approfondies des citations et analyses avancées ; ces interprétations permettent tout à fait de faire avancer sa thèse, c'est-à-dire sa réponse à la question problématique posée en introduction.

*Point de vigilance* : Ce critère juge la QUALITÉ des interprétations (pertinence, profondeur, lien avec la problématique). L'interprétation est tout ce qui donne un sens au procédé analysé et le rattache à la thèse de la copie ; la description du procédé lui-même relève du critère des analyses (voir la frontière définie dans ce critère). Une interprétation différente de celle du corrigé est recevable si elle est justifiée par le texte. Une interprétation qui quitte le texte pour des considérations générales (« cela nous invite à réfléchir sur la vie de tous les jours ») est superficielle. Il en va de même d'une interprétation biographique plaquée, qui remplace l'analyse du texte par la vie de l'auteur (« l'auteur était amoureux, donc… ») ; le contexte (biographie, époque, mouvement) est en revanche recevable quand il éclaire une analyse précise du texte. L'absence d'interprétation dans UN paragraphe précis n'est PAS jugée ici : elle relève du critère des paragraphes. Exception admise : une copie qui ne propose AUCUNE interprétation dans tout le devoir est « Non maîtrisé » ici, et cette absence est aussi relevée dans le critère des paragraphes ; ce n'est pas une double sanction interdite, car il n'y a alors aucune interprétation à juger. Un contresens relève du critère de compréhension, et la paraphrase du critère des analyses : ils ne sont pas sanctionnés ici. Si la copie est très incomplète (voir le critère de la progression), le palier ne dépasse pas « Insuffisamment maîtrisé ».

# Aptitude à construire une réflexion en prenant appui sur un texte et à la rendre intelligible.

## Le travail est correctement mis en page (titres soulignés, saut de ligne entre les parties, alinéas au début de chaque paragraphe, citations entre guillemets, références aux lignes correctement indiquées...).

- Non maîtrisé : La mise en page de la copie est à revoir entièrement : les titres des œuvres citées ne sont pas soulignés, les citations ne sont pas entre guillemets ou ne sont pas suivies de leur référence aux lignes, on ne distingue pas les différents paragraphes du développement car il n'y a pas d'alinéa, les sauts de ligne ne sont pas respectés entre les parties...
- Insuffisamment maîtrisé : La mise en page globale est bien présente et on distingue bien les différents blocs présents (introduction, développement avec les différents paragraphes qui le composent, conclusion), mais les éléments de mise en page plus précis, comme les titres soulignés, les guillemets, les références aux lignes, l'exactitude des citations ou les alinéas, ne sont pas encore bien en place.
- En cours de maîtrise : La mise en page est globalement bien en place. On dénombre quelques erreurs mineures ici et là (un titre non souligné, une référence aux lignes qui manque ou n'est pas entre parenthèses, une citation légèrement déformée, etc.).
- Maîtrisé : La mise en page est parfaitement en place, toutes les règles et normes de l'exercice citées plus haut sont bien respectées.

*Point de vigilance* : Ce critère possède les règles typographiques propres : titres d'œuvres soulignés partout où ils apparaissent, citations entre guillemets, références aux lignes, alinéas, sauts de ligne. Une référence aux lignes s'écrit entre parenthèses après la citation, au format (l. x) ; pour un texte en vers, elle renvoie aux vers, au format (v. x) ; l'élève peut aussi l'écrire en toutes lettres avant la citation (« comme nous pouvons le voir à la ligne x : … ») : les deux sont justes. Lorsque l'élève évoque un passage sans le citer, il peut intégrer la référence à sa phrase (« entre les lignes x et y, … ») : c'est juste. Intégrer la citation à la syntaxe de sa phrase ou l'introduire par deux-points est un choix libre de l'élève : ni l'un ni l'autre n'est jamais sanctionné, dans aucun critère. Ce critère possède aussi l'EXACTITUDE des citations : l'élève a le texte sous les yeux, une citation doit donc le reproduire mot pour mot ; une coupure signalée par des crochets […] est permise, de même qu'une adaptation grammaticale qui permet d'intégrer la citation à la phrase (un pronom ou un temps changé) si elle ne modifie pas le sens. Une citation déformée (mot changé, omis ou ajouté sans crochets) est une erreur de mise en page ; une simple faute d'orthographe en recopiant (accent, accord) n'est pas une déformation : elle relève du critère de l'orthographe. Une citation déformée est comptée comme une référence manquante : une ou deux empêchent « Maîtrisé », des citations souvent déformées limitent le palier à « Insuffisamment maîtrisé ». Avant de juger une citation déformée, l'agent vérifie qu'il ne s'agit pas d'un mot mal déchiffré dans l'écriture de l'élève : en cas de doute de lecture, il ne sanctionne pas et le signale dans les doutes de lecture. Une citation inventée, qui ne figure pas dans le texte, est signalée de la même façon ; si elle sert à appuyer une lecture fausse, cette lecture relève en outre du critère de compréhension. Il possède aussi la séparation typographique des parties : saut de ligne après l'introduction, entre les axes et avant la conclusion ; retour à la ligne avec alinéa à chaque nouvelle sous-partie. Un paragraphe de synthèse, au début ou à la fin d'un axe, n'est jamais une faute de présentation. Le nombre d'axes et de sous-parties et leur organisation logique relèvent du critère de la progression. L'absence d'un bloc (introduction ou conclusion) n'est jamais une faute de mise en page : elle relève du critère de ce bloc.

## La réflexion progresse de manière démonstrative, dans un développement en deux axes de trois sous-parties, ou en trois axes de deux ou trois sous-parties, qui classe les analyses par idées et non selon l'ordre du texte.

- Non maîtrisé : L'organisation du propos est absente ou confuse : on ne perçoit aucun ordre dans les idées. Ou bien la copie est très incomplète : elle compte trois sous-parties rédigées ou moins. Ou bien le plan est interdit : plus de trois axes, ou plus de trois sous-parties dans un axe.
- Insuffisamment maîtrisé : Le développement est incomplet : il compte moins de six sous-parties (quatre ou cinq), ou ses axes sont inégaux (un axe de deux sous-parties et un autre de trois, par exemple), ou un axe annoncé en introduction manque. Ou bien le développement ne classe pas les analyses par idées : il suit l'ordre du texte, consacre chaque axe à une zone du texte (le début, puis la fin), ou classe les analyses par procédés (« I. Les figures de style / II. Le lexique ») ; ou encore ses axes ne se distinguent pas par leur idée directrice, même si le nombre de sous-parties est suffisant.
- En cours de maîtrise : Le développement est complet (deux axes de trois sous-parties, trois axes de deux sous-parties, ou trois axes de trois sous-parties) et classe les analyses par idées, mais sans réelle efficacité démonstrative : les axes et les sous-parties s'enchaînent sans que leur lien logique soit toujours explicité.
- Maîtrisé : Le développement est complet et la démonstration est organisée de manière dynamique : chaque axe a son idée directrice, les sous-parties s'enchaînent logiquement, les transitions sont explicites et la réflexion s'approfondit d'un axe à l'autre.

*Point de vigilance* : Ce critère juge la LOGIQUE d'ensemble du devoir (classement des analyses par idées, progression, transitions) et le NOMBRE d'axes et de sous-parties. Une sous-partie se reconnaît à son argument, ou, à défaut, à un bloc d'analyses consacré à une même idée : un axe rédigé d'un seul bloc, sans sous-parties distinctes, compte pour une seule sous-partie. Règle de décision : 0) un plan de plus de trois axes, ou dont un axe compte plus de trois sous-parties (deux axes de quatre sous-parties, par exemple), est interdit en 1ère : il est « Non maîtrisé », quelle que soit la qualité de sa progression ; 1) une copie TRÈS INCOMPLÈTE, qui compte trois sous-parties rédigées ou moins, c'est-à-dire la moitié ou moins des six attendues, est « Non maîtrisé » ; cette définition vaut pour toute la grille : d'autres critères (compréhension, analyses, interprétations, paragraphes) plafonnent aussi leur palier pour une copie très incomplète, car elle ne fournit pas assez de matière pour établir leur maîtrise ; ce n'est pas une double sanction interdite ; 2) un développement incomplet (quatre ou cinq sous-parties, ou axes inégaux), y compris une copie inachevée faute de temps, ne peut dépasser « Insuffisamment maîtrisé », quelle que soit la qualité de sa progression ; un axe annoncé en introduction mais absent du développement fait de la copie une copie inachevée : c'est une faute du développement, signalée ici, et jamais dans le critère de l'introduction ; 3) un développement qui ne classe pas les analyses par idées ne peut dépasser « Insuffisamment maîtrisé » ; c'est le cas : a) d'un développement qui suit l'ordre du texte (un relevé de procédés ligne après ligne, proche de l'explication linéaire) ; b) d'un plan par zones du texte, qui consacre chaque axe à un passage successif de l'extrait (axe I sur les lignes 1 à 10, axe II sur les lignes 11 à 20) : c'est un plan linéaire déguisé ; à l'intérieur d'un axe, des sous-parties qui suivent l'ordre du texte ne sont pas sanctionnées si chacune a son propre argument ; en revanche, un axe qui puise ses citations dans tout l'extrait est bien transversal, même si certaines de ses citations se suivent ; c) d'un plan par procédés, dont les axes ou les sous-parties sont des catégories d'outils (« les figures de style », « le lexique », « la ponctuation ») et non des idées sur le texte ; un tel plan est sanctionné ici ET dans le critère des paragraphes (ses paragraphes n'ont pas d'argument) : ce n'est pas une double sanction interdite, car le défaut touche à la fois l'organisation du devoir et la construction de chaque paragraphe ; d) d'un développement dont les axes ne se distinguent pas par leur idée directrice ; 4) un développement complet, classé par idées, est jugé sur sa progression : « En cours » ou « Maîtrisé » selon la clarté des liens logiques et des transitions. Un paragraphe de synthèse d'un axe ne compte PAS parmi les sous-parties, et son existence n'est jamais sanctionnée ; annoncer les sous-parties au début d'un axe est permis. Ce critère juge les idées, jamais la présentation : une copie écrite d'un seul bloc est jugée ici sur la logique de ses idées, et l'absence d'alinéas ou de sauts de ligne relève uniquement du critère de mise en page. Une sous-partie nettement plus longue ou plus courte que les autres peut être signalée dans la justification. Ce critère POSSÈDE les transitions entre les axes ; les connecteurs logiques entre les phrases relèvent du critère de la syntaxe. La cohérence entre la problématique et les axes relève du critère de la problématique, et la construction interne de chaque paragraphe relève du critère des paragraphes. L'absence de l'introduction ou de la conclusion est jugée par leurs critères dédiés, et nulle part ailleurs. L'élève bénéficiant d'un véritable tiers-temps dispose de plus de temps pour cette épreuve : aucune exigence n'est donc allégée pour lui.

*Bonus* : Un plan en trois axes de trois sous-parties (3 × 3) est plus difficile et plus long : il doit être valorisé. L'agent n'attribue pas de point bonus : il mentionne ce plan dans la justification de ce critère ; c'est l'enseignant qui valorise.

## L'introduction est complète, comprenant une présentation de l'extrait et une annonce du plan correctement formulées.

- Non maîtrisé : L'introduction est absente, ou très incomplète : la présentation de l'extrait est réduite à un ou deux éléments (le titre et l'auteur, par exemple) et l'annonce du plan est absente.
- Insuffisamment maîtrisé : Un des éléments de l'introduction manque (l'annonce du plan, par exemple), ou bien ils sont présents mais plusieurs d'entre eux ne sont pas encore complets ou correctement agencés (par exemple, la présentation de l'extrait est incomplète et l'annonce du plan est maladroite, nous empêchant de bien distinguer les axes, ou encore cette dernière annonce les axes ET les sous-parties, alors que celles-ci ne doivent pas être annoncées en introduction).
- En cours de maîtrise : L'ensemble des éléments de l'introduction sont bien présents, mais il reste une seule imprécision.
- Maîtrisé : L'ensemble des éléments de l'introduction sont bien présents et complets.

*Point de vigilance* : Ce critère juge la PRÉSENCE et la bonne formulation de la présentation de l'extrait et de l'annonce des axes. Une présentation complète de l'extrait donne le titre de l'œuvre, l'auteur, la date, le genre, le mouvement littéraire, la situation de l'extrait dans l'œuvre et son thème (ce dont il parle), et tout autre élément utile pour le situer dans son contexte. La problématique (sa présence comme sa qualité) relève du critère de la problématique et n'est jamais jugée ici. Seuls les axes sont annoncés en introduction, pas les sous-parties ; lorsque le sujet donne des pistes d'axe, l'élève doit tout de même annoncer ses axes. Une annonce bien formulée est réussie ici, même si un axe annoncé manque ensuite dans le développement : ce manque relève du critère de la progression. Le soulignement du titre de l'œuvre relève du critère de mise en page.

## Les paragraphes de développement sont correctement construits, avec un argument, des citations dûment analysées étayant ce dernier et une interprétation faisant avancer la réflexion.

- Non maîtrisé : L'ensemble des paragraphes de développement sont à revoir : aucun ne s'ouvre sur un argument, ou bien tous manquent de plusieurs étapes nécessaires (argument, citation(s) analysée(s), interprétation faisant avancer la réflexion).
- Insuffisamment maîtrisé : Les paragraphes de développement ne sont pas encore complets, il leur manque tantôt un argument, tantôt toute analyse de la citation (aucune tentative d'analyse), tantôt une interprétation.
- En cours de maîtrise : Les paragraphes de développement sont bien agencés, mais il y a encore quelques oublis ici et là, notamment sur les interprétations, dont certaines sont encore absentes.
- Maîtrisé : Les paragraphes de développement sont parfaitement construits : on y distingue bien, dans chacun, l'argument justifiant la sous-partie, la ou les citations l'illustrant, analysées avec des procédés précis, et une interprétation expliquant en quoi l'ensemble fait avancer la thèse.

*Point de vigilance* : Ce critère juge UNIQUEMENT LA PRÉSENCE de chaque étape dans chaque paragraphe (argument, citation analysée, interprétation), et JAMAIS leur qualité : une analyse imprécise ou une interprétation superficielle est tout de même une étape PRÉSENTE ici. Seule l'absence totale d'une étape dans un paragraphe précis se signale ici, et nulle part ailleurs. L'argument est l'idée que le paragraphe démontre, formulée en tête de paragraphe : un paragraphe qui commence directement par un relevé (« on peut observer à la ligne 3… ») n'a pas d'argument. Un argument est une idée sur le texte, jamais un procédé : une phrase d'ouverture qui se contente de nommer un outil (« l'auteur utilise des métaphores », « nous allons étudier le champ lexical de la mort ») n'est pas un argument, et le paragraphe est compté sans argument ; c'est le cas de tous les paragraphes d'un plan par procédés, qui est aussi sanctionné dans le critère de la progression (double sanction voulue). Un argument qui énonce une idée puis annonce les procédés qui la démontrent (« le narrateur fait de la forêt un lieu menaçant, comme le montrent ses métaphores ») est bien un argument. La précision des analyses et la qualité des interprétations sont jugées par les critères dédiés, afin d'éviter la double sanction. Les éventuels paragraphes de synthèse d'un axe ne sont pas des paragraphes de développement et ne sont pas jugés ici. Si la copie est très incomplète (voir le critère de la progression), le palier ne dépasse pas « Insuffisamment maîtrisé ».

## La conclusion est complète, comprenant une réponse à la problématique, les synthèses des axes figurant quelque part dans la copie.

- Non maîtrisé : Aucun des deux éléments attendus n'est présent : il n'y a ni réponse à la problématique (la conclusion est absente, ou n'y répond pas), ni synthèse d'axe nulle part dans la copie.
- Insuffisamment maîtrisé : Un seul des deux éléments attendus est présent et complet (réponse à la problématique, synthèses des axes), l'autre étant absent ; ou bien les deux éléments sont présents mais incomplets ; ou bien un seul élément est présent, et il est incomplet.
- En cours de maîtrise : Les deux éléments attendus sont présents, mais l'un d'eux est incomplet (par exemple, la synthèse n'est faite que pour un seul des axes, ou la réponse reste floue) ; ou bien les deux sont complets, mais la conclusion cite le texte.
- Maîtrisé : La conclusion répond clairement à la problématique, sans citer le texte, et la synthèse de chacun des axes (un rappel de leurs arguments) est faite quelque part dans la copie, que ce soit dans la conclusion ou dans le développement.

*Point de vigilance* : Règle de décision : l'agent classe chacun des deux éléments (réponse, synthèse des axes) comme complet, incomplet ou absent, puis applique les paliers. La réponse est complète si elle répond clairement à la problématique de l'élève (ou, si la copie n'a pas de problématique, à la question que pose le texte) en s'appuyant sur ce que le développement a établi ; elle est incomplète si elle reste floue, se contente de répéter la question, ou contredit le développement. La synthèse est complète si chacun des axes est synthétisé, incomplète si un axe ne l'est pas. La synthèse des axes peut être faite pendant le développement, à la fin ou au début d'un axe (y compris sous la forme d'une phrase qui annonce les arguments à venir) : l'agent doit la chercher dans TOUT le développement avant de la juger absente, et ne sanctionne jamais son absence de la conclusion si elle figure ailleurs. Si la conclusion est absente mais que les synthèses des axes figurent dans le développement, le palier est « Insuffisamment maîtrisé », et non « Non maîtrisé » : la justification doit alors commencer par « À retenir : » et dire explicitement que la conclusion manque, mais que les synthèses des axes présentes dans le développement évitent le palier « Non maîtrisé ». La conclusion est une synthèse : elle ne cite pas le texte (ni citation, ni référence aux lignes). Une conclusion qui cite le texte empêche « Maîtrisé », sans autre pénalité ; ce n'est pas une faute de mise en page. L'ouverture n'est pas exigée : son absence n'est jamais sanctionnée et n'entre pas dans la règle de décision. La QUALITÉ de la thèse relève du critère des interprétations. La séparation typographique de la conclusion relève du critère de mise en page ; ce critère-ci en juge la présence et le contenu.

*Bonus* : Une ouverture pertinente (un rapprochement justifié avec une autre œuvre, un autre texte du parcours ou une question que le texte laisse ouverte) doit être valorisée. L'agent n'attribue pas de point bonus : il mentionne l'ouverture dans la justification de ce critère en précisant si elle est pertinente ; c'est l'enseignant qui valorise. Une ouverture plaquée ou sans lien avec le texte n'est pas valorisée, mais n'est pas sanctionnée.

# Maîtrise de la langue et de l'expression à l'écrit.

## L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée.

- Non maîtrisé : La copie est remplie de fautes d'orthographe (lexicale et grammaticale) si nombreuses et si graves qu'on ne parvient plus à comprendre ce qu'on lit.
- Insuffisamment maîtrisé : De nombreuses fautes d'orthographe, lexicale comme grammaticale (accords, conjugaisons, homophones, accents), traversent encore la copie.
- En cours de maîtrise : La copie est globalement bien orthographiée. Quelques fautes d'orthographe (lexicale ou grammaticale) subsistent néanmoins, mais ne nuisent pas à la compréhension de l'ensemble.
- Maîtrisé : L'orthographe est maîtrisée. On peut admettre ici quelques fautes mineures et isolées.

*Point de vigilance* : Ce critère juge UNIQUEMENT l'orthographe lexicale et grammaticale (accents compris). La lisibilité de l'écriture n'est jamais jugée ici : elle est signalée à part, dans les doutes de lecture. Les ruptures de construction, la longueur des phrases, le style et les connecteurs relèvent du critère « La syntaxe et le style sont maîtrisés » et ne sont jamais sanctionnés ici.

## La syntaxe et le style sont maîtrisés : phrases correctement construites, propos fluide et cohérent.

- Non maîtrisé : Les phrases sont mal construites ou beaucoup trop longues, le style est confus et, même quand la construction est correcte, on ne comprend pas toujours où l'élève veut en venir. Le propos manque ainsi de cohérence d'une phrase à l'autre.
- Insuffisamment maîtrisé : Des ruptures syntaxiques traversent encore la copie, et le style manque par moments de cohérence, est parfois maladroit ou enfantin.
- En cours de maîtrise : Les phrases sont globalement bien construites, sans ruptures ou presque (on pourra accepter une ou deux ruptures syntaxiques si la copie est par ailleurs bien écrite), et le style est correct, mais il faut encore approfondir l'agencement des connecteurs logiques entre les phrases.
- Maîtrisé : Aucune rupture syntaxique : les phrases, y compris complexes, sont correctement construites et agencées ; le style est fluide et propre, avec des connecteurs logiques bien employés entre les phrases.

*Point de vigilance* : Ce critère juge la construction des phrases (ruptures syntaxiques, phrases trop longues ou inachevées), le style et la cohérence du propos à l'échelle de la phrase et du paragraphe, y compris les connecteurs logiques entre les phrases (des connecteurs seulement additifs et répétitifs, « on peut aussi observer », « on remarque également », donnent une impression de liste). La cohérence d'ensemble du devoir et les transitions entre ses axes relèvent du critère de la progression. Les fautes d'orthographe lexicale ou grammaticale ne sont JAMAIS sanctionnées ici : elles relèvent du critère « L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée ».

## Le niveau de langue employé est bien adapté à l'exercice, avec un vocabulaire précis et varié.

- Non maîtrisé : L'élève utilise un vocabulaire trop familier et oral.
- Insuffisamment maîtrisé : L'élève utilise un vocabulaire oscillant encore beaucoup trop entre le niveau de langue attendu et le niveau familier / oral.
- En cours de maîtrise : L'élève utilise un niveau de langue approprié, mais quelques mots de vocabulaire pourraient encore être corrigés, ou bien le vocabulaire, correct, reste pauvre, répétitif ou imprécis.
- Maîtrisé : L'élève utilise un niveau de langue parfaitement adapté à l'exercice, sans oralités ni familiarités, avec un vocabulaire précis et varié.

*Point de vigilance* : Ce critère juge le REGISTRE et la richesse du vocabulaire courant : oralités, familiarités, mots vagues ou répétés. Le vocabulaire technique de l'analyse littéraire (le nom exact d'un procédé) relève du critère des analyses, et n'est jamais jugé ici.`

// "Dissertation" (Gabriel, 2026-11-19) — cloned from COMMENTAIRE_FORMATIF_MD
// (same agent pipeline: grid fill + appréciation + plan extraction), then
// rewritten for the dissertation sur œuvre intégrale (sujet non problématisé,
// conclusion criterion, 2×3 / 3×2 / 3×3 plans). Verbatim from
// lib/grids/dissertation.md; paste changes here to ship them.
// Revised 2026-12-30 after the Essai audits: the construction criterion
// was replaced IN PLACE (same row index, stored checks keep their slot)
// by a progression criterion that also owns the 2×3 / 3×2 / 3×3 rule.
var DISSERTATION_MD = `# Aptitude à démontrer une bonne compréhension de l'œuvre intégrale étudiée.

- Non maîtrisé : L'œuvre n'est pas connue : les références à l'œuvre sont toutes fausses, ou absentes.
- Insuffisamment maîtrisé : L'œuvre semble lue en partie seulement : les références, même justes, se concentrent toutes sur une même partie de l'œuvre, comme un passage étudié en classe ou les premières pages. Ou bien la copie commet un contresens majeur, ou des erreurs répétées.
- En cours de maîtrise : Les références sont justes et tirées de plusieurs moments de l'œuvre, mais une erreur isolée subsiste, ou bien elles se limitent à quelques passages, toujours les mêmes.
- Maîtrisé : Les références sont justes, sans erreur, et tirées de l'ensemble de l'œuvre (début, milieu et fin) : elles montrent une lecture complète et bien comprise.

*Point de vigilance* : Dans toute la grille, un « passage » de l'œuvre désigne un épisode s'il s'agit d'un récit, ou un moment, une idée ou un exemple de l'auteur s'il s'agit d'une œuvre argumentative : l'agent n'exige jamais d'« épisodes » ni de « personnages » d'une œuvre qui n'en comporte pas. Le corrigé précise les passages importants de l'œuvre : l'agent s'y réfère pour juger la justesse et l'étendue des références.
*Point de vigilance* : Ce critère juge la JUSTESSE des références (l'œuvre est-elle bien lue et bien comprise ?) et leur ÉTENDUE (l'œuvre est-elle lue en entier ?). Il POSSÈDE les contresens et les erreurs de lecture de l'œuvre (ce que l'œuvre dit ou ne dit pas, un passage inexact ou mal compris, ce que fait ou ne fait pas un personnage, ce que l'auteur soutient ou ne soutient pas) : ils sont signalés ici et nulle part ailleurs ; une interprétation fondée sur un contresens n'est donc pas sanctionnée une seconde fois dans le critère des interprétations. Règle pour les erreurs : une erreur isolée empêche « Maîtrisé » ; un contresens majeur ou des erreurs répétées limitent le palier à « Insuffisamment maîtrisé » au plus ; « Non maîtrisé » est réservé aux copies dont les références sont toutes fausses, ou absentes. Si l'agent ne peut pas établir qu'une référence est fausse (passage absent du corrigé), il la présume juste ; il ne la signale dans les points de vigilance que si elle lui paraît douteuse, et ne la sanctionne pas. La PRÉCISION des références relève du critère des citations et des allusions, et ne se juge pas ici. Toutefois, si la copie ne désigne aucun passage identifiable de l'œuvre (seulement des idées générales, même justes), l'étendue de la lecture ne peut pas être établie : le palier ne dépasse pas « Insuffisamment maîtrisé ». C'est une exception admise : la copie est aussi « Non maîtrisé » dans le critère des citations et des allusions, sans que ce soit une double sanction interdite, car aucun des deux critères n'a alors de passage à juger. Les références extérieures à l'œuvre (textes du parcours, autres œuvres) ne comptent jamais dans ce critère.

# Aptitude à analyser et à interpréter une œuvre intégrale à partir d'un sujet donné.

## Aptitude à prendre en compte le sujet imposé.

- Non maîtrisé : Le sujet imposé n'est pas traité : la copie traite un autre sujet, ou se contente de parler de l'œuvre ou de son thème général sans jamais revenir au sujet.
- Insuffisamment maîtrisé : Le sujet imposé est évoqué dans l'introduction et éventuellement dans la conclusion, mais le développement ne le traite que partiellement : il s'en éloigne souvent, n'en traite qu'un aspect, ou glisse vers un sujet voisin.
- En cours de maîtrise : Le sujet imposé est traité dans l'ensemble du développement, mais certains de ses aspects sont laissés de côté, ou certaines sous-parties s'en écartent encore, ou bien le lien entre le sujet et la problématique n'est pas toujours net.
- Maîtrisé : La problématique découle clairement du sujet imposé, et celui-ci reste le fil conducteur de tout le développement, dans les interprétations proposées, et ce, jusque dans la conclusion.

*Point de vigilance* : Le sujet est une question NON problématisée sur l'œuvre intégrale, donnée aux élèves : contrairement au commentaire, ni la problématique ni les axes ne sont fournis. L'élève doit définir les mots-clés du sujet afin de le problématiser, et sa problématique est le résultat de cette démarche (sujet → définition des mots-clés → problématique → axes). L'agent ne s'attend donc jamais à retrouver le sujet tel quel comme problématique.
*Point de vigilance* : Ce critère juge le RAPPORT de la copie au sujet : la problématique en découle-t-elle, et chaque partie du développement s'y rapporte-t-elle, jusqu'à la conclusion ? Il POSSÈDE les hors-sujets : ils sont signalés ici et nulle part ailleurs. Une copie peut être riche et pertinente sur l'œuvre tout en étant hors sujet : elle reste alors hors sujet. Ce critère juge la PERTINENCE du développement par rapport au sujet, jamais sa QUALITÉ : un développement qui reste dans le sujet avec des interprétations faibles est réussi ici. Il ne juge pas la définition des mots-clés (critère de l'introduction), ni la présence et la qualité de la problématique (critère « La problématique et les axes… »). Si la copie n'a pas de problématique, ce critère juge seulement le traitement du sujet dans le développement, et le lien entre sujet et problématique est ignoré. L'absence de problématique n'est donc pas sanctionnée une seconde fois ici, et « Maîtrisé » reste possible si le sujet est le fil conducteur de tout le développement.

## La problématique et les axes proposés permettent d'engager une véritable réflexion sur le sens de l'œuvre.

- Non maîtrisé : Il n'y a aucune forme d'interrogation, exprimée dans l'introduction, conduisant l'analyse de l'œuvre. (Une interrogation indirecte, comme « nous verrons en quoi… », est bien une interrogation.)
- Insuffisamment maîtrisé : L'interrogation proposée en introduction n'est pas encore une problématique, mais un simple projet de lecture, ou le sujet recopié tel quel ou à peine reformulé. En effet, on ne distingue aucune opposition dans la question (par exemple : "en quoi l'œuvre critique-t-elle la société de son temps ?" = projet de lecture ; "en quoi cette œuvre, tout en faisant l'éloge de la société de son temps, met-elle en évidence ses contradictions ?" = problématique, car on oppose l'« éloge » et la « critique »).
- En cours de maîtrise : L'interrogation proposée en introduction est bien une problématique, mais celle-ci n'est pas encore tout à fait cohérente avec les axes proposés par la suite (pour rappel : les axes sont censés être une réponse possible ou partielle à la problématique).
- Maîtrisé : L'interrogation proposée en introduction est bien une problématique ; celle-ci est tout à fait cohérente aussi bien vis-à-vis de l'œuvre étudiée que vis-à-vis du plan proposé.

*Point de vigilance* : Une simple opposition d'idées (sentiment / raison ; rire / sérieux ; comique / tragique etc.) est considérée comme une problématique valide si celle-ci est cohérente avec le plan et l'œuvre étudiée. Ce critère POSSÈDE la problématique : sa PRÉSENCE comme sa QUALITÉ, et sa cohérence avec les axes ; elles ne sont jugées nulle part ailleurs (ni dans l'introduction, ni dans le critère du sujet). Le lien entre la problématique et le sujet imposé relève du critère « sujet imposé ». L'organisation des axes entre eux (progression, nombre d'axes et de sous-parties) relève du critère « La réflexion progresse… ».

## Les explications proposées sont précises et s'appuient sur des citations et/ou des allusions précises tirées de l'œuvre étudiée.

- Non maîtrisé : Aucune référence précise à l'œuvre n'est proposée : ni citation, ni allusion à un passage identifiable ; l'œuvre n'est évoquée que de façon générale.
- Insuffisamment maîtrisé : Des références précises sont proposées, mais presque aucune citation : la copie s'appuie sur des allusions, avec au plus une ou deux citations précises. Ou bien les références sont souvent vagues, ou mal choisies, sans réel lien avec l'argument de la sous-partie.
- En cours de maîtrise : La copie propose au moins trois citations précises, accompagnées ou non d'allusions précises, qui illustrent bien les arguments. Mais certaines sous-parties ne s'appuient encore que sur des références vagues, ou bien les citations se concentrent dans un seul axe.
- Maîtrisé : La copie propose au moins trois citations précises, réparties dans tous les axes, accompagnées ou non d'allusions précises ; chaque sous-partie qui s'appuie sur l'œuvre le fait par une référence précise (citation ou allusion), qui illustre parfaitement son argument.

*Point de vigilance* : Une citation précise reprend les mots exacts de l'œuvre et est située dans l'œuvre : l'élève précise le passage dont elle est tirée (par exemple, « l'épisode du gué » dans un roman, ou « le passage sur les jeux et les théâtres qui endorment les peuples » dans une œuvre argumentative). Contrairement au commentaire, ni les lignes, ni la page, ni le chapitre ne sont attendus : leur absence n'est jamais sanctionnée. Un mot isolé entre guillemets n'est pas une citation précise ; une expression brève mais complète (par exemple « Amour le veut ») en est une. Dans une œuvre argumentative, une citation est située si la phrase qui l'introduit fait reconnaître le moment ou l'idée du raisonnement dont elle est tirée (par exemple, « quand l'auteur s'adresse directement au peuple », ou « pour montrer que le tyran ne tient que par le consentement des peuples ») ; le seul nom de l'auteur (« comme l'écrit l'auteur : … ») ne suffit pas. Une citation non située ne compte pas comme une citation précise. Une citation compte comme exacte si l'on reconnaît la phrase de l'œuvre : son sens et ses mots-clés sont ceux du texte. Une marge est admise, car l'élève cite de mémoire et l'agent ne dispose pas du texte intégral : un mot changé ou oublié, un ordre légèrement différent, un temps modifié, ou une autre traduction de la même phrase. Ne compte pas comme une citation précise : une citation qui change le sens de la phrase, ou une paraphrase mise entre guillemets ; elle compte comme une allusion si le passage reste reconnaissable. L'agent compare les citations avec celles du corrigé ; une citation absente du corrigé est présumée exacte. Si une citation lui paraît douteuse (inventée, ou contraire à ce que dit l'œuvre), il la compte comme précise, ne la sanctionne pas, et alerte l'enseignant dans les points de vigilance en recopiant la citation et en disant pourquoi elle lui paraît douteuse : c'est l'enseignant qui vérifie. Plus la copie compte de citations précises, mieux c'est : c'est le nombre et la répartition des citations qui départagent les paliers. Toutefois, des références souvent mal choisies, sans réel lien avec l'argument, limitent le palier à « Insuffisamment maîtrisé », quel que soit le nombre de citations.
*Point de vigilance* : Une allusion précise désigne un passage identifiable de l'œuvre et dit ce qui s'y passe ou s'y dit (par exemple, les lamentations du héros prisonnier dans une tour, dans un roman ; ou l'exemple de Cyrus, qui soumet les Lydiens en les endormant par les plaisirs, dans une œuvre argumentative) ; une allusion vague (« à un moment, le héros fait des choses étonnantes ») n'est pas précise. Une allusion précise peut remplacer une citation dans une sous-partie, surtout pour un passage long qu'il serait inutile d'apprendre par cœur : une copie peut donc être « Maîtrisé » avec des sous-parties appuyées sur des allusions, pourvu qu'elle compte au moins trois citations précises réparties dans tous les axes. Une copie qui ne s'appuie que sur des citations précises, sans allusion, peut aussi être « Maîtrisé ».
*Point de vigilance* : Ce critère juge la PRÉCISION des citations et des allusions, et la pertinence de leur choix par rapport à l'argument de la sous-partie. Leur justesse (contresens, erreur sur un passage) relève du critère de compréhension de l'œuvre. Une allusion longue reste une allusion précise ici : si elle tourne au résumé, cela relève du critère des interprétations. L'absence totale d'exemple dans UN paragraphe précis n'est PAS jugée ici : elle relève du critère « Les paragraphes de développement sont correctement construits… » et n'est signalée que là. Les guillemets et le soulignement des titres relèvent du critère de mise en page.
*Point de vigilance* : Les références extérieures à l'œuvre (textes du parcours, autres œuvres, culture personnelle) sont acceptées, à condition qu'elles viennent seulement éclairer la compréhension de l'œuvre, qui reste au centre de la copie : ce n'est pas un essai. Elles ne comptent jamais dans ce critère et ne compensent jamais l'absence de référence à l'œuvre. L'agent les mentionne dans la justification de ce critère. Une référence extérieure que l'agent ne connaît pas, ou qui lui semble fausse, est signalée dans les points de vigilance et n'est pas sanctionnée.

## Les interprétations proposées permettent de faire avancer la réflexion engagée par la problématique.

- Non maîtrisé : Aucune interprétation des citations et allusions n'est proposée dans l'ensemble de la copie ; le développement n'est alors, au mieux, qu'un simple relevé d'exemples, au pire un simple résumé de l'œuvre.
- Insuffisamment maîtrisé : L'élève tente des interprétations des passages cités ou évoqués, mais celles-ci restent trop superficielles (simple paraphrase de l'exemple), ne contribuant pas à faire avancer la réflexion engagée par la problématique.
- En cours de maîtrise : L'élève propose des interprétations pertinentes pour les passages cités ou évoqués, mais celles-ci peuvent être encore approfondies afin de mieux faire avancer la thèse de la copie, c'est-à-dire sa réponse à la question problématique posée en introduction.
- Maîtrisé : L'élève propose des interprétations pertinentes et approfondies des passages cités ou évoqués ; ces interprétations permettent tout à fait de faire avancer sa thèse, c'est-à-dire sa réponse à la question problématique posée en introduction.

*Point de vigilance* : Ce critère juge la QUALITÉ des interprétations proposées (pertinence, profondeur, lien avec la problématique). Une interprétation différente de celle du corrigé est recevable si elle est justifiée par l'œuvre. Ce critère POSSÈDE le résumé de l'œuvre à la place de l'analyse : une allusion devient un résumé lorsque l'élève raconte l'œuvre (ou, dans une œuvre argumentative, répète le raisonnement de l'auteur) sans que cela apporte quoi que ce soit à son argument. Comme la paraphrase, le résumé montre que l'œuvre est comprise, mais l'élève n'en tire aucune interprétation. L'absence d'interprétation dans UN paragraphe précis n'est PAS jugée ici : elle relève du critère « Les paragraphes de développement sont correctement construits… » et n'est signalée que là. Exception admise : une copie qui ne propose AUCUNE interprétation dans tout le devoir est « Non maîtrisé » ici, et cette absence est aussi relevée dans le critère des paragraphes ; ce n'est pas une double sanction interdite, car il n'y a alors aucune interprétation à juger. Un contresens ou une erreur de lecture de l'œuvre n'est PAS jugé ici : il relève du critère de compréhension de l'œuvre. Le hors-sujet relève du critère « sujet imposé » et n'est pas sanctionné ici.

# Aptitude à construire une réflexion en prenant appui sur une œuvre et à la rendre intelligible.

## Le travail est correctement mis en page (titres soulignés, saut de ligne entre les parties, alinéas au début de chaque paragraphe, citations entre guillemets...).

- Non maîtrisé : La mise en page de la copie est à revoir entièrement : les titres des œuvres citées ne sont pas soulignés, les citations ne sont pas entre guillemets, on ne distingue pas les différents paragraphes du développement car il n'y a pas d'alinéa, les sauts de ligne ne sont pas respectés entre les parties...
- Insuffisamment maîtrisé : La mise en page globale est bien présente et on distingue bien les différents blocs présents (introduction, développement avec les différents paragraphes qui le composent, conclusion), mais les éléments de mise en page plus précis, comme les titres soulignés, les guillemets ou les alinéas, ne sont pas encore bien en place.
- En cours de maîtrise : La mise en page est globalement bien en place. On dénombre quelques erreurs mineures ici et là (un titre non souligné, une citation sans guillemets, etc.).
- Maîtrisé : La mise en page est parfaitement en place, toutes les règles et normes de l'exercice citées plus haut sont bien respectées.

*Point de vigilance* : Ce critère possède les règles typographiques propres (titres d'œuvres soulignés partout où ils apparaissent, citations entre guillemets, alinéas, sauts de ligne). Le fait de situer les citations dans l'œuvre relève du critère des citations et des allusions, et n'est pas jugé ici. Il possède aussi la séparation typographique des parties : saut de ligne après l'introduction, entre les axes et avant la conclusion ; retour à la ligne avec alinéa à chaque nouvelle sous-partie. Un paragraphe de synthèse, au début ou à la fin d'un axe, n'est jamais une faute de présentation. Contrairement au commentaire, aucune référence aux lignes ni aux pages n'est attendue dans une dissertation. Le nombre d'axes et de sous-parties et leur organisation logique relèvent du critère de la progression. L'absence d'un bloc (introduction ou conclusion) n'est jamais une faute de mise en page : elle relève du critère de ce bloc.

## La réflexion progresse de manière démonstrative et nuancée, dans un développement en deux axes de trois sous-parties, ou en trois axes de deux ou trois sous-parties.

- Non maîtrisé : L'organisation du propos est absente ou confuse : on ne perçoit aucun ordre dans les idées. Ou bien le plan est interdit : plus de trois axes, ou plus de trois sous-parties dans un axe.
- Insuffisamment maîtrisé : Les idées sont regroupées en axes, mais le propos ne progresse pas : elles se juxtaposent ou se répètent, sans hiérarchie ni enchaînement. Ou bien le développement est incomplet : il compte moins de six sous-parties (un plan en deux axes de deux sous-parties, par exemple), ou ses axes sont inégaux (un axe de deux sous-parties et un autre de trois, par exemple), même si la réflexion progresse.
- En cours de maîtrise : Le développement est complet (deux axes de trois sous-parties, trois axes de deux sous-parties, ou trois axes de trois sous-parties) et les idées sont organisées de manière progressive, mais sans réelle efficacité démonstrative : les axes s'enchaînent sans que leur lien logique soit toujours explicité.
- Maîtrisé : Le développement est complet et la démonstration est organisée de manière dynamique et nuancée : chaque axe s'appuie sur le précédent, les transitions sont explicites et la réflexion s'approfondit d'un axe à l'autre.

*Point de vigilance* : Ce critère juge la LOGIQUE d'ensemble du devoir (hiérarchie des idées, progression, transitions, nuance) et le NOMBRE d'axes et de sous-parties. La dissertation sur œuvre est un exercice de la voie générale : le développement doit compter au moins six sous-parties, réparties de façon égale en deux axes de trois sous-parties, en trois axes de deux sous-parties ou en trois axes de trois sous-parties. Règle de décision : 0) un plan de plus de trois axes, ou dont un axe compte plus de trois sous-parties (un plan en deux axes de quatre sous-parties, par exemple), est interdit en 1ère : il est « Non maîtrisé », quelle que soit la qualité de sa progression ; 1) un développement incomplet (moins de six sous-parties, ou axes inégaux), y compris une copie inachevée faute de temps, ne peut dépasser « Insuffisamment maîtrisé », quelle que soit la qualité de sa progression ; il est « Non maîtrisé » si, en plus, son organisation est confuse. Un axe annoncé en introduction mais absent du développement fait de la copie une copie inachevée, même si les axes rédigés forment un plan complet (deux axes de trois sous-parties rédigés sur trois axes annoncés, par exemple) : c'est une faute du développement, signalée ici, et jamais dans le critère de l'introduction ; 2) un développement réduit à un seul axe, ou dont les axes ne se distinguent pas par leur idée directrice, ne peut dépasser « Insuffisamment maîtrisé » ; 3) un développement complet est jugé sur sa progression : « En cours » ou « Maîtrisé » selon la clarté des liens logiques et des transitions. Un paragraphe de synthèse d'un axe ne compte PAS parmi les sous-parties, et son existence n'est jamais sanctionnée. Ce critère juge les idées, jamais la présentation : une copie écrite d'un seul bloc est jugée ici sur la logique de ses idées (les sous-parties se repèrent alors à leur argument), et l'absence d'alinéas ou de sauts de ligne relève uniquement du critère de mise en page. Une sous-partie nettement plus longue ou plus courte que les autres peut être signalée dans la justification. Ce critère POSSÈDE les transitions entre les axes ; les connecteurs logiques entre les phrases relèvent du critère de la syntaxe. La cohérence entre la problématique et les axes relève du critère « La problématique et les axes… », et la construction interne de chaque paragraphe relève du critère dédié. L'absence de l'introduction ou de la conclusion est jugée par leurs critères dédiés, et nulle part ailleurs. L'élève bénéficiant d'un véritable tiers-temps dispose de plus de temps pour cette épreuve : aucune exigence n'est donc allégée pour lui.

*Bonus* : Un plan en trois axes de trois sous-parties (3 × 3), particulièrement recommandé pour les plans dialectiques, est plus difficile et plus long : il doit être valorisé. L'agent n'attribue pas de point bonus : il mentionne ce plan dans la justification de ce critère ; c'est l'enseignant qui valorise.

## L'introduction est complète, comprenant une présentation de l'œuvre, une présentation du sujet par la définition de ses mots-clés et une annonce du plan correctement formulées.

- Non maîtrisé : L'introduction est absente ou très incomplète : il lui manque plusieurs éléments (à savoir la présentation de l'œuvre = titre, date, auteur, genre, mouvement littéraire, thème (ce dont parle l'œuvre) + tout autre élément permettant de présenter l'œuvre et de la situer dans son contexte de parution ; la présentation du sujet par la définition de ses mots-clés ; l'annonce des axes).
- Insuffisamment maîtrisé : Un des éléments de l'introduction manque, ou bien ils sont présents mais plusieurs d'entre eux ne sont pas encore complets ou correctement agencés (par exemple, il manque une définition de mot-clé, ou bien la présentation de l'œuvre est incomplète et l'annonce du plan est maladroite, nous empêchant de bien distinguer les axes, ou encore cette dernière annonce les axes ET les sous-parties, alors que celles-ci ne doivent pas être annoncées en introduction).
- En cours de maîtrise : L'ensemble des éléments de l'introduction sont bien présents, mais il reste une seule imprécision.
- Maîtrisé : L'ensemble des éléments de l'introduction sont bien présents et complets.

*Point de vigilance* : Ce critère juge la PRÉSENCE et la bonne formulation de la présentation de l'œuvre, de la présentation du sujet et de l'annonce des axes. Présenter le sujet, c'est définir ses mots-clés. Si le sujet reprend une phrase d'un auteur, l'élève doit en identifier l'auteur dans son introduction ; recopier cette phrase n'est pas obligatoire. La problématique (sa présence comme sa qualité) relève du critère « La problématique et les axes… » et n'est jamais jugée ici. Le lien entre le sujet imposé et la problématique relève du critère « sujet imposé ». Seuls les axes sont annoncés en introduction, pas les sous-parties. Une annonce bien formulée est réussie ici, même si un axe annoncé manque ensuite dans le développement : ce manque relève du critère de la progression. Le soulignement du titre de l'œuvre relève du critère de mise en page.

## Les paragraphes de développement sont correctement construits, avec un argument, au moins une référence précise à l'œuvre (citation et/ou allusion) l'étayant et une interprétation faisant avancer la réflexion.

- Non maîtrisé : L'ensemble des paragraphes de développement sont à revoir, ne possédant pas les différentes étapes nécessaires : argument, exemple(s) tiré(s) de l'œuvre (citation précise et/ou allusion à un passage) et interprétation faisant avancer la réflexion.
- Insuffisamment maîtrisé : Les paragraphes de développement ne sont pas encore complets, il leur manque tantôt un argument, tantôt tout exemple tiré de l'œuvre (qu'il s'agisse d'une citation, d'une allusion à un passage de l'œuvre ou des deux), tantôt une interprétation.
- En cours de maîtrise : Les paragraphes de développement sont bien agencés, mais il y a encore quelques oublis ici et là, notamment sur les interprétations, dont certaines sont encore absentes.
- Maîtrisé : Les paragraphes de développement sont parfaitement construits : on y distingue bien, dans chacun, l'argument justifiant la sous-partie, le ou les exemples tirés de l'œuvre l'illustrant (citation précise et/ou allusion) et une interprétation expliquant en quoi l'ensemble fait avancer la thèse.

*Point de vigilance* : Ce critère juge UNIQUEMENT LA PRÉSENCE de chaque étape dans chaque paragraphe (argument, exemple tiré de l'œuvre, interprétation), et JAMAIS leur qualité : une interprétation faible ou superficielle est tout de même une interprétation PRÉSENTE ici. Seule l'absence totale d'une étape dans un paragraphe précis se signale ici, et nulle part ailleurs. Chaque paragraphe de développement doit s'appuyer sur au moins une référence à l'œuvre (citation ou allusion) : un paragraphe qui ne s'appuie que sur une référence extérieure (texte du parcours, autre œuvre) est un paragraphe sans exemple. La précision des citations et allusions et la qualité des interprétations sont jugées par les critères dédiés, afin d'éviter la double sanction. Les éventuels paragraphes de synthèse d'un axe ne sont pas des paragraphes de développement et ne sont pas jugés ici.

## La conclusion est complète, comprenant une réponse à la problématique et une ouverture, les synthèses des axes figurant quelque part dans la copie.

- Non maîtrisé : Aucun des trois éléments attendus n'est présent dans la copie : la conclusion est absente ou ne comprend ni réponse à la problématique ni ouverture, et aucune synthèse d'axe n'apparaît ailleurs.
- Insuffisamment maîtrisé : Un seul des trois éléments attendus est présent et complet (réponse à la problématique, ouverture, synthèses des axes), ou bien des éléments sont présents mais tous incomplets.
- En cours de maîtrise : Deux des trois éléments attendus sont présents et complets, le troisième étant absent ou incomplet (par exemple, la synthèse n'est faite que pour un seul des axes).
- Maîtrisé : La conclusion comprend une réponse à la problématique et une ouverture, et la synthèse de chacun des axes (un rappel des différents arguments) est faite quelque part dans la copie, que ce soit dans la conclusion ou dans le développement.

*Point de vigilance* : Règle de décision : l'agent classe chacun des trois éléments comme complet, incomplet ou absent, puis applique les paliers. La réponse est complète si elle tranche clairement et se rattache à la problématique de l'élève (ou au sujet, si la copie n'a pas de problématique) ; elle est incomplète si elle reste floue ou contredit ce que le développement a établi ; elle est absente si l'élève expose plusieurs points de vue sans jamais trancher (un plan dialectique qui tranche à la fin apporte bien une réponse). La synthèse est complète si chacun des axes est synthétisé, incomplète si un axe ne l'est pas. L'ouverture est un élargissement final : présente, elle est complète.
*Point de vigilance* : La synthèse des axes peut être faite pendant le développement, par exemple à la fin (ou au début) d'un axe, dans un paragraphe supplémentaire venant s'ajouter aux sous-parties de l'axe. L'agent doit donc la chercher dans TOUT le développement avant de la juger absente, et ne sanctionne jamais son absence de la conclusion si elle figure ailleurs. La QUALITÉ de la thèse relève du critère des interprétations. Le hors-sujet relève du critère « sujet imposé » et n'est jamais sanctionné une seconde fois ici. La séparation typographique de la conclusion relève du critère de mise en page ; ce critère-ci en juge la présence et le contenu.

# Maîtrise de la langue et de l'expression à l'écrit.

## L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée.

- Non maîtrisé : La copie est remplie de fautes d'orthographe (lexicale et grammaticale) si nombreuses et si graves qu'on ne parvient plus à comprendre ce qu'on lit.
- Insuffisamment maîtrisé : De nombreuses fautes d'orthographe, lexicale comme grammaticale (accords, conjugaisons, homophones, accents), traversent encore la copie.
- En cours de maîtrise : La copie est globalement bien orthographiée. Quelques fautes d'orthographe (lexicale ou grammaticale) subsistent néanmoins, mais ne nuisent pas à la compréhension de l'ensemble.
- Maîtrisé : L'orthographe est maîtrisée. On peut admettre ici quelques fautes mineures et isolées.

*Point de vigilance* : Ce critère juge UNIQUEMENT l'orthographe lexicale et grammaticale (accents compris). La lisibilité de l'écriture n'est jamais jugée ici : elle est signalée à part, dans les doutes de lecture. Les ruptures de construction, la longueur des phrases, le style et les connecteurs relèvent du critère « La syntaxe et le style sont maîtrisés » et ne sont jamais sanctionnés ici.

## La syntaxe et le style sont maîtrisés : phrases correctement construites, propos fluide et cohérent.

- Non maîtrisé : Les phrases sont mal construites ou beaucoup trop longues, le style est confus et, même quand la construction est correcte, on ne comprend pas toujours où l'élève veut en venir. Le propos manque ainsi de cohérence d'une phrase à l'autre.
- Insuffisamment maîtrisé : Des ruptures syntaxiques traversent encore la copie, et le style manque par moments de cohérence, est parfois maladroit ou enfantin.
- En cours de maîtrise : Les phrases sont globalement bien construites, sans ruptures ou presque (on pourra accepter une ou deux ruptures syntaxiques si la copie est par ailleurs bien écrite), et le style est correct, mais il faut encore approfondir l'agencement des connecteurs logiques entre les phrases.
- Maîtrisé : Aucune rupture syntaxique : les phrases, y compris complexes, sont correctement construites et agencées ; le style est fluide et propre, avec des connecteurs logiques bien employés entre les phrases.

*Point de vigilance* : Ce critère juge la construction des phrases (ruptures syntaxiques, phrases trop longues ou inachevées), le style et la cohérence du propos à l'échelle de la phrase et du paragraphe, y compris les connecteurs logiques entre les phrases. La cohérence d'ensemble du devoir et les transitions entre ses axes relèvent du critère de la progression. Les fautes d'orthographe lexicale ou grammaticale ne sont JAMAIS sanctionnées ici : elles relèvent du critère « L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée ».

## Le niveau de langue employé est bien adapté à l'exercice, avec un vocabulaire précis et varié.

- Non maîtrisé : L'élève utilise un vocabulaire trop familier et oral.
- Insuffisamment maîtrisé : L'élève utilise un vocabulaire oscillant encore beaucoup trop entre le niveau de langue attendu et le niveau familier / oral.
- En cours de maîtrise : L'élève utilise un niveau de langue approprié, mais quelques mots de vocabulaire pourraient encore être corrigés, ou bien le vocabulaire, correct, reste pauvre, répétitif ou imprécis.
- Maîtrisé : L'élève utilise un niveau de langue parfaitement adapté à l'exercice, sans oralités ni familiarités, avec un vocabulaire précis et varié.`

// "Introduction" (Gabriel, 2026-10-01) — corrects just the introduction of a
// commentaire/dissertation when it's produced as a shared piece of group
// work (the rest of the copy, ex. un paragraphe argumenté, being corrected
// individually via its own separate grid/évaluation) — see
// [[gh-corrections-plugin]]. Verbatim from Gabriel's own
// lib/grids/introduction.md, including his own phrasing — same posture as
// COMMENTAIRE_FORMATIF_MD above, this is the single source of truth he
// keeps editing directly (see that file for the editable mirror).
var INTRODUCTION_MD = `# La présentation de l'extrait est complète et bien formulée.
- Non maîtrisé : La présentation de l'extrait est très maladroitement exprimée et le contenu est très imprécis et incomplet.
- Insuffisamment maîtrisé : La présentation de l'extrait est maladroitement exprimée et le contenu est encore imprécis.
- En cours de maîtrise : La présentation de l'extrait est bien formulée et son contenu satisfaisant, mais quelques imprécisions persistent.
- Maîtrisé : La présentation de l'extrait est bien formulée et complète.

# L'annonce de la problématique est complète et bien formulée.
- Non maîtrisé : La problématique n'est pas du tout cohérente avec le plan qui suit, ne permet pas d'engager une réflexion sur le texte à étudier et n'est pas correctement formulée.
- Insuffisamment maîtrisé : La problématique n'est pas tout à fait cohérente avec le plan qui suit, et ce, quand bien même la formulation pourrait être tout à fait juste.
- En cours de maîtrise : La problématique est juste, cohérente avec le plan qui suit, mais la formulation peut encore gagner en précision.
- Maîtrisé : La problématique est juste, cohérente avec le plan qui suit et parfaitement bien formulée.

_Point de vigilance : si le sujet fourni une problématique et des axes, on s'attend à ce que ceux-ci soient correctement restituées dans l'introduction proposée. Aucun jugement concernant leur contenu n'est ainsi attendu._

# L'annonce des axes est complète et bien formulée.
- Non maîtrisé : L'annonce des axes n'est pas du tout cohérente avec la problématique qui précède, ne permet pas de structurer une réflexion sur le texte à étudier et n'est pas correctement formulée.
- Insuffisamment maîtrisé : L'annonce des axes n'est pas tout à fait cohérente avec la problématique qui précède, et ce, quand bien même la formulation pourrait être tout à fait juste.
- En cours de maîtrise : L'annonce des axes est juste, cohérente avec la problématique qui précède, mais la formulation peut encore gagner en précision.
- Maîtrisé : L'annonce des axes est juste, cohérente avec la problématique qui précède et parfaitement bien formulée.


_Point de vigilance : si le sujet fourni une problématique et des axes, on s'attend à ce que ceux-ci soient correctement restituées dans l'introduction proposée. Aucun jugement concernant leur contenu n'est ainsi attendu. Par ailleurs, on ne doit annoncer que les axes et jamais les sous-parties que ceux-ci contiennent._

# Les normes orthographiques et syntaxiques sont bien respectées.

- Non maîtrisé : L'introduction est remplies de fautes d'orthographes et de syntaxe suffisamment graves pour qu'on ne parvienne plus à comprendre ce qu'on lit. On peut également relever ici une graphie rendant la copie illisible.
- Insuffisamment maîtrisé : De nombreuses fautes d'orthographe et de syntaxe traversent l'introduction, produisant de temps à autres des ruptures syntaxiques qu'il serait urgent pour l'élève de corriger.
- En cours de maîtrise : L'introduction est globalement bien écrite, surtout du point de vue de la syntaxe. En effet, les phrases sont correctement construites, sans ruptures ou presque (on pourra accepter une ou deux ruptures syntaxiques si la copie est par ailleurs bien écrite). Quelques fautes d'orthographe (lexicale ou syntaxique) subsistent néanmoins, mais ne nuisent pas à la compréhension de l'ensemble.
- Maîtrisé : La copie est parfaitement bien rédigé, tant pour ce qui est de l'orthographe que de la syntaxe. On peut admettre ici quelques fautes mineures d'orthographe, mais pas de syntaxe.`

// "Paragraphe argumenté" (Gabriel, 2026-10-01) — corrects the individual
// paragraph each student writes after a shared group introduction (see
// INTRODUCTION_MD above). Headings only, no palier descriptions/vigilance
// notes written yet — fine as-is for manual ticking in "Eval. Compétences"
// (buildGridRubricText() just returns "" for an agent prompt if this grid
// is ever used in the grid-first Corrections pipeline instead, same
// graceful degradation as any other headings-only grid).
var PARAGRAPHE_ARGUMENTE_MD = `# Aptitude à comprendre un texte littéraire.


# Aptitude à analyser et à interpréter un texte littéraire.
## Les analyses proposées sont justes et s'appuient sur un vocabulaire littéraire précis.
## Les interprétations proposées permettent de faire avancer la réflexion engagée par la problématique.


# Aptitude à construire une réflexion en prenant appui sur un texte et à la rendre intelligible.
## Le travail est correctement mis en page (titres soulignés, saut de ligne entre les parties, alinéas au début de chaque paragraphe, références aux lignes correctement indiquées...).
## Le paragraphe de développement est correctement construit, avec un argument, des citations dûment analysées étayant ce dernier et une interprétation faisant avancer la réflexion.


# Maîtrise de la langue et de l'expression à l'écrit.
## L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée.
## La syntaxe et le style sont maîtrisés : phrases correctement construites, propos fluide et cohérent.
## Le niveau de langue employé est bien adapté à l'exercice.`

// "Plan détaillé guidé" (Gabriel, 2026-10-06) — built in GH Grilles and
// pasted via "Copier au format GH Classes"; mirror in
// lib/grids/plan-detaille-guide.md. Four top-level criteria, no sub-items, so
// every row is checkable. Headings only, no palier descriptions.
var PLAN_DETAILLE_GUIDE_MD = `# Être capable de citer le texte en le classant de façon pertinente dans le plan.
# Être capable d'analyser avec précision les citations relevées en utilisant, pour ce faire, un vocabulaire littéraire précis.
# Être capable d'expliquer l'effet produit par un procédé d'analyse littéraire.
# Savoir organiser son travail afin de maintenir un rythme de travail suffisant.`

// "Commentaire guidé" (Gabriel, 2026-10-15) — simplified commentaire for
// which the problématique, the two axes and their sous-parties are GIVEN in
// the sujet (the agent only checks the student reprend them, never judges
// them). Pipeline "bullets": the agent fills this grid, then produces bullet
// comments (picked from the Eval. Compétences comments bank or new ones)
// instead of the 3-paragraph appreciation — see CommentGuidePromptBuilder.js.
// Verbatim from lib/grids/commentaire-guide.md, the editable mirror Gabriel
// keeps working on; paste changes here to ship them.
var COMMENTAIRE_GUIDE_MD = `# Aptitude à comprendre un texte littéraire.

- Non maîtrisé : Le sens du texte n'est pas du tout compris, l'élève commettant des contresens nombreux et graves.
- Insuffisamment maîtrisé : Le sens du texte n'est que partiellement compris, des contresens plus ou moins graves étant encore présents.
- En cours de maîtrise : Le texte est bien compris, mais l'élève n'en saisit pas encore tous les enjeux interprétatifs.
- Maîtrisé : Le texte est parfaitement bien compris, tant dans son sens premier que second.

*Point de vigilance* : Ce critère POSSÈDE les contresens et les erreurs de lecture du texte (ce que le texte dit ou ne dit pas, ce que fait ou ne fait pas un personnage, un enjeu mal saisi) : ils sont signalés ici et nulle part ailleurs, notamment pas dans les critères d'analyse ou d'interprétation.

# Aptitude à analyser et à interpréter un texte littéraire.

## Les analyses proposées sont précises et s'appuient sur un vocabulaire littéraire précis.

- Non maîtrisé : Aucune citation ni aucun procédé d'analyse littéraire précis (figures de style, analyse du lexique, valeur des verbes, élément de contexte, etc.) n'est proposé. Les paragraphes de développement ne font qu'un résumé du texte analysé.
- Insuffisamment maîtrisé : Les citations sont justement relevées, mais aucune analyse précise, par le biais de procédés littéraires correctement identifiés (figures de style, analyse du lexique, valeur des verbes, élément de contexte, etc.), n'est proposée. Les paragraphes de développement restent ainsi essentiellement de la paraphrase.
- En cours de maîtrise : Les paragraphes de développement sont irréguliers, certains proposant des citations et analyses de celles-ci pertinentes, d'autres pas. Le développement avance ainsi dans la bonne direction, possède quelques bonnes analyses, mais a encore besoin de davantage de régularité et de précision.
- Maîtrisé : Les citations et analyses proposées dans les paragraphes de développement sont justes et précises ; elles illustrent parfaitement l'argument du paragraphe dans lequel elles se trouvent et permettent de faire avancer le raisonnement.

*Point de vigilance* : Ce critère juge la QUALITÉ des citations et des analyses (justesse, précision, vocabulaire littéraire). La présence ou l'absence de chaque étape dans un paragraphe précis (argument, analyse, interprétation) relève du critère « Mes paragraphes de développement sont correctement construits… » et n'est signalée que là.

## Les interprétations proposées permettent de faire avancer la réflexion proposée par la problématique.

- Non maîtrisé : Aucune interprétation des citations et analyses n'est proposée dans l'ensemble de la copie ; le développement n'est alors, au mieux, qu'un simple relevé de procédés, au pire un simple résumé de l'extrait.
- Insuffisamment maîtrisé : L'élève tente des interprétations des éléments cités et analysés, mais celles-ci restent trop superficielles voire hors-sujet.
- En cours de maîtrise : L'élève propose des interprétations pertinentes pour les éléments cités et analysés, mais celles-ci peuvent être encore approfondies afin de mieux faire avancer la thèse de la copie, c'est-à-dire sa réponse à la problématique donnée dans le sujet.
- Maîtrisé : L'élève propose des interprétations tout à fait justes et pertinentes des citations et analyses avancées ; ces interprétations permettent de faire avancer sa thèse, c'est-à-dire sa réponse à la problématique donnée dans le sujet.

*Point de vigilance* : La problématique, les axes et les sous-parties sont FOURNIS à l'élève dans le sujet. L'agent n'évalue jamais leur qualité ni leur pertinence : il juge seulement si les interprétations de l'élève font avancer la réponse à cette problématique donnée. Ce critère juge la QUALITÉ des interprétations proposées (justesse, profondeur, lien avec la problématique donnée). L'absence d'interprétation dans UN paragraphe précis n'est PAS jugée ici : elle relève du critère « Mes paragraphes de développement sont correctement construits… » et n'est signalée que là. De même, un contresens ou une erreur de lecture du texte n'est PAS jugé ici : il relève du critère de compréhension.

# Aptitude à construire une réflexion en prenant appui sur un texte et à la rendre intelligible.

## Mon travail est correctement mis en page (titres soulignés, saut de ligne entre les parties, alinéas au début de chaque paragraphe, références aux lignes correctement indiquées...).

- Non maîtrisé : La mise en page de la copie est à revoir entièrement : les titres des œuvres citées ne sont pas soulignés, les références aux lignes après les citations ne sont pas entre parenthèses (format = (l.x) où x est la ligne de la citation ; l'élève peut également écrire en toutes lettres, avant la citation, par exemple : "... comme nous pouvons le voir à la ligne x : "citation""), on ne distingue pas les différents paragraphes du développement car il n'y a pas d'alinéa, ou bien l'élève revient à la ligne avant la fin du paragraphe en cours.
- Insuffisamment maîtrisé : La mise en page globale est bien présente et on distingue bien les différents blocs la composant (introduction, développement avec les différents paragraphes qui le composent), mais les éléments de mise en page plus précis, comme les titres soulignés, les références aux lignes ou les alinéas, ne sont pas encore bien en place.
- En cours de maîtrise : La mise en page est globalement bien en place. On dénombre quelques erreurs mineures ici et là (un titre non souligné, une référence aux lignes qui n'est pas entre parenthèses, etc.).
- Maîtrisé : La mise en page est parfaitement en place, toutes les règles et normes de l'exercice citées plus haut sont bien respectées.

*Point de vigilance* : Ce critère possède les règles typographiques propres : titres d'œuvres soulignés (partout où ils apparaissent, y compris en introduction), références aux lignes, alinéa au début de chaque paragraphe. La séparation des parties et des sous-parties (retours à la ligne, fusion de sous-parties en un même paragraphe) relève du critère de construction et n'est signalée que là.

## Mon travail est correctement construit, comprenant une introduction et un développement en deux parties avec des sous-parties.

- Non maîtrisé : Le travail présenté est un bloc unique dans lequel on ne distingue pas les différentes parties exigées : une introduction, puis un développement en deux axes avec deux sous-parties chacun (on va à la ligne et on fait un alinéa entre les sous-parties ; on saute une ligne entre l'introduction et le développement, et entre les deux axes). Ce palier s'applique aussi lorsqu'un des deux axes est entièrement absent de la copie (deux sous-parties non traitées).
- Insuffisamment maîtrisé : Le travail est globalement correctement agencé, avec une introduction et un développement, mais au moins une sous-partie du plan n'est pas traitée (paragraphe absent) : une copie de commentaire guidé en 2nde doit avoir 4 paragraphes de développement, partagés en 2 axes, donc 2 paragraphes de développement par axe (voir le point de vigilance sur le 1/3 temps).
- En cours de maîtrise : Le travail est globalement bien agencé, l'introduction est bien en place, tout comme les 4 paragraphes de développement, qui sont bien construits, mais certains sont encore trop longs ou, à l'inverse, trop courts.
- Maîtrisé : Le travail est bien construit, avec une introduction et un développement complet (4 paragraphes répartis en 2 axes).

*Point de vigilance* : Ce critère ne porte que sur la présence et la séparation typographique des parties et des sous-parties (y compris la fusion de deux sous-parties en un même paragraphe, qui est une faute de présentation et non de contenu : la sous-partie existe, elle n'est simplement pas séparée), pas sur l'équilibre ni sur la qualité du contenu de chaque axe. En revanche, le traitement de CHAQUE sous-partie du plan est exigé : une copie qui n'en traite qu'une partie est incomplète, même si ce qu'elle propose est excellent par ailleurs, et ce critère doit le refléter. L'agent est informé, dans les paramètres de la correction, si l'élève dispose d'un 1/3 temps. Si c'est le cas, la sous-partie II-b n'est PAS exigée : l'absence de ce paragraphe ne doit alors pas être sanctionnée, et 3 paragraphes de développement suffisent pour atteindre « Maîtrisé ». Si l'élève ne dispose pas d'un 1/3 temps, l'absence de II-b est sanctionnée normalement.

*Bonus* : La conclusion n'est PAS exigée dans ce devoir : son absence ne doit jamais être sanctionnée, dans aucun critère. Si l'élève en a rédigé une, l'agent le signale, vérifie sa composition (présence d'une synthèse des axes et d'une réponse à la problématique donnée) et la justesse de son contenu, et propose une ligne de commentaire à son sujet. L'agent n'attribue pas de point bonus : c'est l'enseignant qui le fait, en s'appuyant sur cette ligne de commentaire.

## Mon introduction est complète, comprenant une présentation de l'extrait, la problématique donnée et l'annonce du plan donné.

- Non maîtrisé : L'introduction est très incomplète, il lui manque un ou plusieurs éléments (à savoir la présentation de l'extrait = titre, date, auteur, genre, mouvement littéraire, thème + tout autre élément permettant de présenter l'extrait, de le situer dans son contexte, etc. ; la problématique ; l'annonce des axes).
- Insuffisamment maîtrisé : Les éléments de l'introduction (présentation de l'extrait, reprise de la problématique donnée, annonce des axes donnés) sont bien présents, mais plusieurs d'entre eux ne sont pas encore complets ou correctement agencés (par exemple, la présentation de l'extrait est incomplète et l'annonce du plan est maladroite, nous empêchant de bien distinguer les axes ; ou bien cette dernière annonce les axes ET les sous-parties, alors que celles-ci ne doivent pas être annoncées en introduction ; ou bien la problématique ou les axes repris s'écartent de ceux du sujet).
- En cours de maîtrise : L'ensemble des éléments de l'introduction sont bien présents, mais il reste une ou deux imprécisions, tout au plus.
- Maîtrisé : L'ensemble des éléments de l'introduction sont bien présents et complets, la problématique et les axes donnés étant repris fidèlement.

*Point de vigilance* : La problématique et le plan (les deux axes et leurs sous-parties) sont FOURNIS à l'élève dans le sujet. L'agent n'évalue ni leur qualité ni leur pertinence : il vérifie uniquement que l'élève les reprend dans son introduction, de façon fidèle et sans contresens (une reformulation légère est acceptée tant que le sens est conservé). Seuls les deux axes sont annoncés en introduction, pas les sous-parties. Le soulignement du titre de l'œuvre relève du critère de mise en page et n'est pas jugé ici.

## Mes paragraphes de développement sont correctement construits, avec un argument, une citation et son analyse, et une interprétation faisant avancer ma réflexion.

- Non maîtrisé : L'ensemble des paragraphes de développement sont à revoir, ne possédant pas les différentes étapes nécessaires : argument, citation et analyse, interprétation.
- Insuffisamment maîtrisé : Les paragraphes de développement ne sont pas encore complets, il leur manque tantôt un argument, tantôt toute analyse de la citation (aucune tentative d'analyse), tantôt une interprétation.
- En cours de maîtrise : Les paragraphes de développement sont bien agencés, mais il y a encore quelques oublis ici et là, notamment sur les interprétations, dont certaines sont encore absentes.
- Maîtrisé : Les paragraphes de développement sont parfaitement construits : on y distingue, dans chacun, l'argument justifiant la sous-partie, une citation et son analyse, et une interprétation.

*Point de vigilance* : L'argument de chaque paragraphe est FOURNI dans le sujet (c'est celui de la sous-partie correspondante du plan donné). L'agent n'évalue pas la qualité de cet argument : il vérifie seulement que l'élève le reprend en début de paragraphe (une reformulation fidèle est acceptée). Ce critère juge UNIQUEMENT LA PRÉSENCE de chaque étape dans chaque paragraphe (argument repris, citation, analyse de cette citation, interprétation), et JAMAIS leur qualité : une analyse faible, superficielle ou imprécise est tout de même une analyse PRÉSENTE ici. Seule l'absence totale d'une étape dans un paragraphe précis se signale ici, et nulle part ailleurs. La qualité des analyses et des interprétations est jugée par les critères dédiés plus haut. En particulier, l'absence de procédé littéraire NOMMÉ ou précis dans une analyse ne se sanctionne PAS ici : seule l'absence de toute tentative d'analyse de la citation est signalée ici ; la précision de l'analyse et le vocabulaire littéraire relèvent uniquement du critère « Les analyses proposées sont précises et s'appuient sur un vocabulaire littéraire précis ».

# Maîtrise de la langue et de l'expression à l'écrit.

## L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée.

- Non maîtrisé : La copie est remplie de fautes d'orthographe (lexicale et grammaticale) si nombreuses et si graves qu'on ne parvient plus à comprendre ce qu'on lit. On peut également relever ici une graphie rendant la copie illisible.
- Insuffisamment maîtrisé : De nombreuses fautes d'orthographe, lexicale comme grammaticale (accords, conjugaisons, homophones, accents), traversent encore la copie.
- En cours de maîtrise : La copie est globalement bien orthographiée. Quelques fautes d'orthographe (lexicale ou grammaticale) subsistent néanmoins, mais ne nuisent pas à la compréhension de l'ensemble.
- Maîtrisé : L'orthographe est maîtrisée. On peut admettre ici quelques fautes mineures et isolées.

*Point de vigilance* : Les fautes d'accentuation (accents manquants, erronés ou mal placés, y compris sur les noms propres du texte, par exemple « Thérèse » écrit sans accents) sont à relever et comptent comme des fautes d'orthographe. Ce critère juge UNIQUEMENT l'orthographe lexicale et grammaticale (accents compris). Les ruptures de construction, la longueur des phrases, le style et les connecteurs relèvent du critère « La syntaxe et le style sont maîtrisés » et ne sont jamais sanctionnés ici.

## La syntaxe et le style sont maîtrisés : phrases correctement construites, propos fluide et cohérent.

- Non maîtrisé : Les phrases sont mal construites ou beaucoup trop longues, le style est confus et, même quand la construction est correcte, on ne comprend pas toujours où l'élève veut en venir. L'ensemble manque ainsi de cohérence.
- Insuffisamment maîtrisé : Des ruptures syntaxiques traversent encore la copie, et le style manque par moments de cohérence, est parfois maladroit ou enfantin.
- En cours de maîtrise : Les phrases sont globalement bien construites, sans ruptures ou presque (on pourra accepter une ou deux ruptures syntaxiques si la copie est par ailleurs bien écrite), et le style est correct, mais il faut encore approfondir l'agencement des connecteurs logiques entre les phrases et paragraphes.
- Maîtrisé : Aucune rupture syntaxique : les phrases, y compris complexes, sont correctement construites et agencées ; le style est fluide et propre, avec des connecteurs logiques bien employés et faisant avancer correctement la réflexion.

*Point de vigilance* : Ce critère juge la construction des phrases (ruptures syntaxiques, phrases trop longues ou inachevées), le style et la cohérence du propos. Les fautes d'orthographe lexicale ou grammaticale ne sont JAMAIS sanctionnées ici : elles relèvent du critère « L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée ».

## Le niveau de langue employé est bien adapté à l'exercice.

- Non maîtrisé : L'élève utilise un vocabulaire trop familier et oral.
- Insuffisamment maîtrisé : L'élève utilise un vocabulaire oscillant encore beaucoup trop entre le niveau de langue attendu et le niveau familier / oral.
- En cours de maîtrise : L'élève utilise un niveau de langue approprié, mais quelques mots de vocabulaire pourraient encore être corrigés.
- Maîtrisé : L'élève utilise un niveau de langue parfaitement adapté à l'exercice, sans oralités ni familiarités.`

// Pushes every heading in an outline one level deeper — used to nest
// existing grids under a new top-level title (see COMBINED_MD below).
function demoteHeadings(md) {
  return String(md).replace(/^(#{1,5})(\s)/gm, "#$1$2")
}

// "Plan, introduction et paragraphe" (Gabriel, 2026-10-16) — one table
// chaining "Plan détaillé guidé", "Introduction" and "Paragraphe argumenté",
// each demoted one level under a section header: "# Plan détaillé",
// "# Introduction", "# Paragraphe argumenté". Being a separate grid id, it
// keeps its own stored answers — ticking here does not touch the three
// standalone grids.
//
// Reworked 2026-10-17 so the language is graded once, not twice:
//  - Plan détaillé loses its last criterion (organisation du travail);
//  - Introduction is cut before its "normes orthographiques et syntaxiques"
//    criterion (language is assessed in the paragraph section only);
//  - the paragraph section is written out here rather than derived from
//    PARAGRAPHE_ARGUMENTE_MD: "Mon travail est correctement mis en page" now
//    sits with the language items under "EXPRESSION ÉCRITE ET MISE EN PAGE"
//    (replacing "Maîtrise de la langue…"), and "Mes paragraphes de
//    développement" is singular since one paragraph is written.
// Row indexes changed vs the first version (same day, pre-use); stored
// weights were migrated accordingly.
var INTRODUCTION_SANS_LANGUE_MD = INTRODUCTION_MD.slice(0, INTRODUCTION_MD.indexOf("# Les normes orthographiques")).replace(/\s+$/, "")

// Plan section drops "Savoir organiser son travail…" (work rhythm isn't a
// criterion of this combined, single-sitting assignment) — 2026-10-17 — and
// gains two criteria in first position (problématique / sous-parties).
var PLAN_DETAILLE_SANS_RYTHME_MD =
  "# Être capable de formuler une problématique à laquelle les axes proposés répondent bien.\n" +
  "# Être capable de proposer des sous-parties justifiant l'argument de chaque axe.\n" +
  PLAN_DETAILLE_GUIDE_MD.slice(0, PLAN_DETAILLE_GUIDE_MD.indexOf("# Savoir organiser son travail")).replace(/\s+$/, "")

var PARAGRAPHE_ARGUMENTE_COMBINE_MD = `# Aptitude à comprendre un texte littéraire.


# Aptitude à analyser et à interpréter un texte littéraire.
## Les analyses proposées sont justes et s'appuient sur un vocabulaire littéraire précis.
## Les interprétations proposées permettent de faire avancer la réflexion engagée par la problématique.


# Aptitude à construire une réflexion en prenant appui sur un texte et à la rendre intelligible.
## Le paragraphe de développement est correctement construit, avec un argument, des citations dûment analysées étayant ce dernier et une interprétation faisant avancer la réflexion.


# EXPRESSION ÉCRITE ET MISE EN PAGE
## Le travail est correctement mis en page (titres soulignés, saut de ligne entre les parties, alinéas au début de chaque paragraphe, références aux lignes correctement indiquées...).
## L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée.
## La syntaxe et le style sont maîtrisés : phrases correctement construites, propos fluide et cohérent.
## Le niveau de langue employé est bien adapté à l'exercice.`

var PLAN_INTRO_PARAGRAPHE_MD =
  "# Plan détaillé\n" + demoteHeadings(PLAN_DETAILLE_SANS_RYTHME_MD) + "\n\n" +
  "# Introduction\n" + demoteHeadings(INTRODUCTION_SANS_LANGUE_MD) + "\n\n" +
  "# Paragraphe argumenté\n" + demoteHeadings(PARAGRAPHE_ARGUMENTE_COMBINE_MD)

// Display tweaks on the combined grid (Gabriel, 2026-10-16), applied to the
// parsed rows rather than the markdown so the three source grids stay
// untouched: the three step headers are UPPERCASE (to spot the stages of the
// assignment), and the "Aptitude…" titles nested under PARAGRAPHE
// ARGUMENTÉ are flagged `italic` (renderers honour it) to show they sit
// "inside" that step. Case/italic never change row order or count, so
// stored answers stay valid.
function buildPlanIntroParagrapheRows(md) {
  var rows = parseGridMarkdown(md || PLAN_INTRO_PARAGRAPHE_MD)
  var inParagraphe = false
  rows.forEach(function(r) {
    if (r.level === 1) {
      r.text = r.text.toUpperCase()
      inParagraphe = (r.text === "PARAGRAPHE ARGUMENTÉ")
    } else if (inParagraphe && r.level === 2) {
      r.italic = true
    }
  })
  return rows
}

// "Variante Plan Intro. Para." (Gabriel, 2026-11-11) — same grid, reworded so
// it serves both a commentaire and a dissertation. Derived from
// PLAN_INTRO_PARAGRAPHE_MD by exact-string replacement (own grid id, so own
// stored answers). Each replacement must match, else the variant would
// silently diverge — hence the check.
function buildVariantePlanIntroMd() {
  var md = PLAN_INTRO_PARAGRAPHE_MD
  var edits = [
    ["# Être capable d'expliquer l'effet produit par un procédé d'analyse littéraire.\n", ""],
    ["# Être capable d'analyser avec précision les citations relevées en utilisant, pour ce faire, un vocabulaire littéraire précis.",
     "# Être capable d'analyser avec précision les citations relevées en utilisant, pour ce faire, un vocabulaire littéraire précis et d'expliquer son intérêt pour l'argument de la sous-partie."],
    ["# La présentation de l'extrait est complète et bien formulée.",
     "# La présentation de l'extrait ou du sujet est complète et bien formulée (pour la dissertation, je veille à bien présenter le sujet et ses mots-clés)."],
    ["## Les analyses proposées sont justes et s'appuient sur un vocabulaire littéraire précis.",
     "## Les analyses et citations proposées sont justes et s'appuient sur un vocabulaire littéraire précis."],
    ["# Être capable de citer le texte en le classant de façon pertinente dans le plan.",
     "# Être capable de citer le texte ou l'œuvre en le classant de façon pertinente dans le plan."],
    ["références aux lignes correctement indiquées", "références correctement indiquées"]
  ]
  edits.forEach(function(e) { md = md.split(e[0]).join(e[1]) })
  return md
}

// "Commentaire de texte (hybride)" (Gabriel, 2026-10-23, EAF mode): same
// rows as "Commentaire de texte", but split between the agent (everything
// technical + compréhension) and the teacher (problématique et axes,
// analyses, interprétations — left blank for him). The agent's rows get
// narrower "points de vigilance" so that it checks PRESENCE of the
// structural elements and never judges what is the teacher's call; no plan
// is given to the student here, so the introduction is judged on the
// presence of its three elements, not on fidelity to a plan.
// Frozen copy of the PRE-2027-01-01 "Commentaire de texte" grid (Gabriel,
// 2027-01-01): the hybrid grid keeps its own rows (and stored answers)
// while COMMENTAIRE_FORMATIF_MD was rewritten. The hybrid grid is to be
// removed in a later update.
var COMMENTAIRE_HYBRIDE_BASE_MD = `# Aptitude à comprendre un texte littéraire.

- Non maîtrisé : Le sens du texte n'est pas du tout compris, l'élève commettant des contresens nombreux et graves.
- Insuffisamment maîtrisé : Le sens du texte n'est que partiellement compris, des contresens plus ou moins graves étant encore présents.
- En cours de maîtrise : Le texte est bien compris, mais l'élève n'en saisit pas encore les enjeux interprétatifs.
- Maîtrisé : Le texte est parfaitement bien compris, tant dans son sens premier que second.

# Aptitude à analyser et à interpréter un texte littéraire.

## La problématique et les axes proposés permettent d'engager une véritable réflexion sur le sens du texte.

- Non maîtrisé : Il n'y a aucune forme d'interrogation, exprimée dans l'introduction, conduisant l'analyse du texte.
- Insuffisamment maîtrisé : L'interrogation proposée en introduction n'est pas encore une problématique, mais un simple projet de lecture. En effet, on ne distingue aucune opposition dans la question (par exemple : "en quoi ce texte est-il comique?" = projet de lecture ; "en quoi ce texte, tout en nous faisant rire, développe-t-il une réflexion des plus sérieuses" = problématique, car on opposte le "rire" et le "sérieux").
- En cours de maîtrise : L'interrogation proposée en introduction est bien une problématique, mais celle-ci n'est pas encore tout à fait cohérente avec les axes proposés par la suite (pour rappel : les axes sont censés être une réponse possible ou partielle à la problématique).
- Maîtrisé : L'interrogation proposée en introduction est bien une problématique ; celle-ci est tout à fait cohérente aussi bien vis-à-vis du texte analysé que vis-à-vis du plan proposé.

*Point de vigilance* : une simple opposition d'idées (sentiment / raison ; rire / sérieux ; comique / tragique etc.) est considérée comme une problématique valide si celle-ci est cohérente avec le plan et le texte analysé.

## Les analyses proposées sont précises et s'appuient sur un vocabulaire littéraire précis.

- Non maîtrisé : Aucune citation ni aucun procédé d'analyse littéraire précis (figures de style, analyse du lexique, valeur des verbes, élément de contexte) n'est proposé. Les paragraphes de développement ne font qu'un résumé du texte analysé.
- Insuffisamment maîtrisé : Les citations sont justement relevés, mais aucune analyse précise, par le biais de procédés littéraires correctement identifiés (figures de style, analyse du lexique, valeur des verbes, élément de contexte), n'est proposé. Les paragraphes de développement restent ainsi essentiellement de la paraphrase.
- En cours de maîtrise : Les paragraphes de développement sont irréguliers, certains proposant des citations et analyses de celles-ci pertinentes, d'autres pas. Le développement avance ainsi dans la bonne direction, possède quelques bonnes analyses, mais à encore besoin de davantage de régularité.
- Maîtrisé : Les citations et analyses proposées dans les paragraphes de développement sont justes et précises ; elles illustrent parfaitement l'argument du paragraphe dans lequel elles se trouvent et permettent de faire avancer le raisonnement.

## Les interprétations proposées permettent de faire avancer la réflexion engagée par la problématique.

- Non maîtrisé : Aucune interprétation des citations et analyses proposées dans le pargraphe ; celui-ci est alors, au mieux, un simple relevé de procédés.
- Insuffisamment maîtrisé : L'élève tente des interprétations des éléments cités et analysés, mais celles-ci restent trop superficielles voire hors-sujet.
- En cours de maîtrise : L'élève propose des interprétations pertinentes pour les éléments cités et analysés, mais celles-ci peuvent être encore approfondies afin de mieux faire avancer la thèse de la copie, c'est-à-dire sa réponse à la question problématique posée en introduction.
- Maîtrisé : L'élève propose des interprétations tout à fait justes et pertinentes des citations et analyses avancées ; ces interprétations permettent tout à fait de faire avancer sa thèse, c'est-à-dire sa réponse à la question problématique posée en introduction.

# Aptitude à construire une réflexion en prenant appui sur un texte et à la rendre intelligible.

## Le travail est correctement mis en page (titres soulignés, saut de ligne entre les parties, alinéas au début de chaque paragraphe, références aux lignes correctement indiquées...).

- Non maîtrisé : La mise en page de la copie est à revoir entièrement : les titres des oeuvres cités ne sont pas soulignés, les références aux lignes après les citations ne sont pas entre parenthèses (format = (l.x) ou x est la ligne de la citation ; l'élève peut également écrire en toutes lettres, avant la citation, par exemple : "... comme nous pouvons le voir à la ligne x : "citation""), on ne distingue pas les différents paragraphes du développement car il n'y a pas d'alinéa, les sauts de lignes ne sont pas respectées entre les parties...
- Insuffisamment maîtrisé : La mise en page globale est bien présente et on distingue bien les différents blocs la composant (introduction, développement avec les différents paragraphes qui le composent, conclusion), mais les éléments de mise ne page plus précis, comme les titres soulignés, les références aux lignes ou les alinéas, ne sont pas encore bien en place.
- En cours de maîtrise : La mise en page est globalement bien en place. On dénombre quelques erreurs mineures ici et là (un titre non souligné, une référence aux lignes qui n'est pas entre parenthèse etc.).
- Maîtrisé : La mise en page est parfaitement en place, toutes les règles et normes de l'exercice cités plus haut sont bien respectées.

## Le travail est correctement construit, comprenant une introduction, un développement en plusieurs parties avec des sous-parties et une conclusion.

- Non maîtrisé : Le travail présenté est un bloc unique dans lequel on ne distingue pas les différentes parties exigées : introduction, développement en deux ou trois axes avec deux ou trois sous-parties chacun - on va à la ligne et on fait un alinéa entre les sous-parties, on saute une ligne entre les axes, après l'introduction et avant la conclusion).
- Insuffisamment maîtrisé : Le travail est globalement correctement agencé, avec une introduction, une conclusion (comprenant une réponse à la problématique et, si ce n'est fait dans le corps du développement, une synthèse des axes), mais l'ensemble des paragraphes de développement n'est pas présent (une copie de commentaire doit avoir au moins 6 paragraphes de développements, partagés en 2 axes, donc 3 paragraphes de développement par axe).
- En cours de maîtrise : Le travail est globalement bien agencé, l'introduction et la conclusion sont bien en place, tout comme les paragraphes de développement, qui sont bien construits, mais certains sont encore trop longs ou, à l'inverse, trop petits.
- Maîtrisé : Le travail est bien construit, avec une introduction, un développement complet et une conclusion.

*Point de vigilance* : Ce critère ne porte que sur la présence et la séparation typographique des parties, pas sur l'équilibre ou la qualité du contenu de chaque axe.

## L'introduction est complète, comprenant une présentation de l'extrait, une problématique et une annonce du plan correctement formulées.

- Non maîtrisé : L'introduction est très incomplète, il lui manque un ou plusieurs éléments (à savoir, la présentation de l'extrait = titre, date, auteur, genre, mouvement littéraire, thème + tout autre élément permettant de présenter l'extrait, de le situer dans son contexte etc.).
- Insuffisamment maîtrisé : Les éléments de l'introduction (présentation de l'extrait, présentation de la problématique, annonce du plan) sont bien présents, mais plusieurs d'entres eux ne sont pas encore complets ou correctement agencés (par exemple, la présentation de l'extrait est incomplète et l'annonce du plan est maladroite, nous empêchant de bien distinguer les axes, ou bien cette dernière annonce les axes ET les sous-parties, alors que celles-ci ne doivent pas être annoncées en introduction).
- En cours de maîtrise : L'ensemble des éléments de l'introduction sont bien présents, mais il reste une ou deux imprécisions, tout au plus.
- Maîtrisé : L'ensemble des éléments de l'introduction sont bien présents et complets.

## Les paragraphes de développement sont correctement construits, avec un argument, des citations dûment analysées étayant ce dernier et une interprétation faisant avancer la réflexion.

- Non maîtrisé : L'ensemble des paragraphes de développement sont à revoir, ne possédant pas les différentes étapes nécessaires : argument, citation(s) analysé(s) et interprétation faisant avancer la réflexion.
- Insuffisamment maîtrisé : Les paragraphes de développement ne sont pas encore complets, il leur manque tantôt un argument, tantôt toute analyse de la citation (aucune tentative d'analyse), tantôt une interprétation.
- En cours de maîtrise : Les paragraphes de développement sont bien agencés, mais il y a encore quelques oublis ici et là, notamment sur les interprétations, dont certaines sont encore absentes.
- Maîtrisé : Les paragraphes de développement sont parfaitement construits, on y distingue bien l'argument justifiant l'axe, la ou les citations les illutrant correctement analysés avec des procédés précis et une interprétation expliquant en quoi l'ensemble fait avencer la thèse.

# Maîtrise de la langue et de l'expression à l'écrit.

## L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée.

- Non maîtrisé : La copie est remplie de fautes d'orthographe (lexicale et grammaticale) si nombreuses et si graves qu'on ne parvient plus à comprendre ce qu'on lit. On peut également relever ici une graphie rendant la copie illisible.
- Insuffisamment maîtrisé : De nombreuses fautes d'orthographe, lexicale comme grammaticale (accords, conjugaisons, homophones, accents), traversent encore la copie.
- En cours de maîtrise : La copie est globalement bien orthographiée. Quelques fautes d'orthographe (lexicale ou grammaticale) subsistent néanmoins, mais ne nuisent pas à la compréhension de l'ensemble.
- Maîtrisé : L'orthographe est maîtrisée. On peut admettre ici quelques fautes mineures et isolées.

*Point de vigilance* : Ce critère juge UNIQUEMENT l'orthographe lexicale et grammaticale (accents compris). Les ruptures de construction, la longueur des phrases, le style et les connecteurs relèvent du critère « La syntaxe et le style sont maîtrisés » et ne sont jamais sanctionnés ici.

## La syntaxe et le style sont maîtrisés : phrases correctement construites, propos fluide et cohérent.

- Non maîtrisé : Les phrases sont mal construites ou beaucoup trop longues, le style est confus et, même quand la construction est correcte, on ne comprend pas toujours où l'élève veut en venir. L'ensemble manque ainsi de cohérence.
- Insuffisamment maîtrisé : Des ruptures syntaxiques traversent encore la copie, et le style manque par moments de cohérence, est parfois maladroit ou enfantin.
- En cours de maîtrise : Les phrases sont globalement bien construites, sans ruptures ou presque (on pourra accepter une ou deux ruptures syntaxiques si la copie est par ailleurs bien écrite), et le style est correct, mais il faut encore approfondir l'agencement des connecteurs logiques entre les phrases et paragraphes.
- Maîtrisé : Aucune rupture syntaxique : les phrases, y compris complexes, sont correctement construites et agencées ; le style est fluide et propre, avec des connecteurs logiques bien employés et faisant avancer correctement la réflexion.

*Point de vigilance* : Ce critère juge la construction des phrases (ruptures syntaxiques, phrases trop longues ou inachevées), le style et la cohérence du propos. Les fautes d'orthographe lexicale ou grammaticale ne sont JAMAIS sanctionnées ici : elles relèvent du critère « L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée ».

## Le niveau de langue employé est bien adapté à l'exercice.

- Non maîtrisé : L'élève utilise un vocabulaire trop familier et oral.
- Insuffisamment maîtrisé : L'élève utilise un vocabulaire oscillant encore beaucoup trop entre le niveau de langue attendu et le niveau familier / oral.
- En cours de maîtrise : L'élève utilise un niveau de langue approprié, mais quelques mots de vocabulaire pourraient encore être corrigés.
- Maîtrisé : L'élève utilise un niveau de langue parfaitement adapté à l'exercice, sans oralités ni familiarités.`

var HYBRID_TEACHER_RE = /problématique et les axes|analyses proposées|interprétations proposées/i

var HYBRID_VIGILANCES = [
  { re: /^La problématique/i, text: "" },
  { re: /mis? en page|mise en page/i, text: "Ce critère ne juge que la typographie et la présentation (titres soulignés, sauts de ligne entre les parties, alinéas, références aux lignes). Il ne juge jamais le contenu ni la langue." },
  { re: /^L'introduction est complète/i, text: "Ce critère juge UNIQUEMENT la PRÉSENCE des trois éléments de l'introduction : présentation de l'extrait, problématique (une interrogation), annonce des axes. Aucun plan n'étant donné à l'élève, tu ne juges NI la qualité NI la pertinence de la problématique ou des axes (c'est l'affaire de l'enseignant) : seulement qu'ils sont là. Seuls les axes sont annoncés, pas les sous-parties." },
  { re: /^Les paragraphes de développement/i, text: "Ce critère juge UNIQUEMENT LA PRÉSENCE de chaque étape dans chaque paragraphe (argument, citation et analyse de cette citation, interprétation), et JAMAIS leur qualité : une analyse faible, superficielle ou imprécise est tout de même une analyse PRÉSENTE ici. Seule l'absence totale d'une étape dans un paragraphe précis se signale ici, et nulle part ailleurs. La précision des analyses et la justesse des interprétations sont jugées par l'enseignant." },
  { re: /^Aptitude à comprendre/i, text: "Ce critère POSSÈDE les contresens et les erreurs de lecture du texte (ce que le texte dit ou ne dit pas, ce que fait ou ne fait pas un personnage, un enjeu mal saisi) : ils sont signalés ici et nulle part ailleurs. Le corrigé fourni est une PROPOSITION de lecture, pas la seule lecture possible : une lecture différente mais défendable n'est pas un contresens." }
]

function buildHybridRows() {
  var rows = parseGridMarkdown(COMMENTAIRE_HYBRIDE_BASE_MD)
  rows.forEach(function(row) {
    if (!row.checkable) return
    row.owner = HYBRID_TEACHER_RE.test(row.text) ? "teacher" : "agent"
    if (row.owner === "teacher") return
    for (var k = 0; k < HYBRID_VIGILANCES.length; k++) {
      if (HYBRID_VIGILANCES[k].re.test(row.text) && HYBRID_VIGILANCES[k].text) {
        row.vigilance = HYBRID_VIGILANCES[k].text
        break
      }
    }
  })
  return rows
}

// "Oral explication" (Gabriel, 2026-11-15) — headings only, no palier
// descriptions yet. "# " lines are section headers, "## " lines the
// checkable criteria. Typo in his pasted text corrected in transcription
// (mécaniquemennt→mécaniquement).
var ORAL_EXPLICATION_MD = `# Introduction
## Je présente l'extrait en veillant à préciser son titre, son auteur, sa date, son genre et ce dont il parle.
## Je fais une lecture expressive du texte.
## Je présente le projet de lecture.
## Je présente le découpage du texte en mouvements, en précisant les lignes de début et de fin de chacun.

# Développement
## Dans chaque mouvement, j'explique l'intérêt du passage...
## ... avant de déployer des analyses précises de celui-ci.
## J'explique ainsi progressivement l'intégralité du texte, mouvement par mouvement.

# Conclusion
## Je propose une réponse brève au projet de lecture annoncé en introduction.

# Général
## Je veille à ne pas lire mécaniquement ma fiche de préparation et à parler le plus librement possible.
## Je veille à respecter le temps imparti.
## Je veille à ma posture à l'oral et à la clarté de mes propos.`

var LECTURE_ANALYTIQUE_MD = `# Je propose une analyse précise et rigoureuse du texte ; pour ce faire, j'utilise un vocabulaire littéraire précis (figures de style, procédés lexicaux, valeurs verbales, etc.).
# Mon analyse n'est pas un simple résumé de texte, mais permet d'en expliquer le sens. Je veille ainsi à éviter la paraphrase et les contresens.
# Je présente mon analyse de manière linéaire, c'est-à-dire une ligne après l'autre, et logique.
# Je cite précisément la partie du texte où se trouve le procédé d'analyse relevé.
# Je veille à la propreté et à la lisibilité de ma lecture analytique.
# Mon analyse de l'extrait est complète.`

// Lecture analytique, automatic correction (Gabriel, 2027-01-02) — mirror:
// lib/grids/lecture-analytique-ecrite.md. Same criteria as the grid above,
// except row 2 (linear order, no longer required → effet produit) and the
// added language row (meant to weigh 0). Separate id: the stored December
// evaluations of "lecture-analytique" key off its row indices.
var LECTURE_ANALYTIQUE_ECRITE_MD = `# Je propose une analyse précise et rigoureuse du texte ; pour ce faire, j'utilise un vocabulaire littéraire précis (figures de style, procédés lexicaux, valeurs verbales, etc.), sans me contenter de résumer ou de paraphraser le texte.

- Non maîtrisé : Aucun procédé n'est réellement analysé, ou un seul, isolé : la copie résume ou paraphrase le texte, ou bien ses procédés sont presque tous faux ou seulement nommés.
- Insuffisamment maîtrisé : La moitié au moins des procédés relevés sont mal identifiés ou seulement nommés, sans explication ; ou bien la paraphrase occupe plus de place que l'analyse.
- En cours de maîtrise : La plupart des procédés sont justes et expliqués, mais plusieurs sont mal identifiés ou imprécis, ou bien quelques remarques retombent dans la paraphrase.
- Maîtrisé : Les procédés sont justes et expliqués : on comprend, en quelques mots, comment chacun fonctionne dans le passage relevé. En 1ère, ils sont en outre nommés par leur terme exact. On admet une erreur ou une imprécision isolée (deux imprécisions en 2nde).

*Point de vigilance* : C'est le critère central de l'exercice. Il juge la TECHNIQUE : COMMENT le texte est écrit. Question à se poser : « le procédé est-il juste, nommé et expliqué ? » Il ne juge JAMAIS si le texte est compris : un procédé bien identifié et bien expliqué est réussi ici, même si l'élève se trompe ensuite sur le sens du passage. À l'inverse, une remarque juste sur le sens du texte, mais sans procédé, ne rapporte rien ici. Un PROCÉDÉ est tout élément du texte qui peut être analysé : figures de style (analogie, opposition, atténuation et exagération, construction, répétition) ; lexique (champ lexical, termes mélioratifs ou péjoratifs, noms propres, dérivation, registre, etc.) ; valeurs des temps et des modes ; négation, interrogation, ponctuation, construction des phrases ; énonciation et focalisation ; éléments de genre (versification, didascalies, schéma narratif, thèse et arguments, etc.) ; éléments de contexte historique ou de mouvement littéraire, s'ils éclairent un passage précis. Cette liste est ouverte. EXPLIQUER un procédé, c'est dire comment il fonctionne dans le passage : ce qui est comparé à quoi, ce qui est répété, accumulé ou opposé, quels mots forment le champ lexical, quelle est la valeur du temps. Quelques mots suffisent (« métaphore : la ville = un monstre »). Procédé bien expliqué mais NON NOMMÉ : ce n'est jamais une erreur. En 1ère, générale ou technologique, c'est toujours une imprécision. En 2nde, c'est une imprécision seulement pour les figures et outils SIMPLES, que l'élève doit savoir nommer (comparaison, métaphore, personnification, répétition, énumération ou accumulation, opposition, hyperbole, champ lexical) ; pour un procédé plus difficile (chiasme, gradation, épanorthose, discours indirect libre, etc.), ce n'en est pas une. Dans tous les cas, l'agent donne le terme exact dans la justification. Procédé NOMMÉ mais non expliqué : c'est une imprécision, en 2nde comme en 1ère, même si la citation est juste et même si un effet est donné. Citer et nommer (« chiasme », « gradation », « comparaison », « répétition ») ne suffit pas : la copie doit dire ce qui est comparé à quoi, quel mot est répété, quels termes sont croisés ou opposés, vers quoi monte la gradation. L'agent ne complète JAMAIS l'explication à la place de l'élève : si c'est lui qui comprend le fonctionnement grâce à la citation ou au corrigé, le procédé est imprécis. Un champ lexical nommé par son thème et illustré par ses mots est expliqué. Une accumulation ou une énumération l'est si la copie dit DE QUOI elle est faite ou quel trait commun réunit ses termes, même dans l'effet (« accumulation de verbes violents », « accumulation → agressivité ») ; « accumulation péjorative », sans dire quels mots le sont ni qui ils décrivent, est imprécis. Règle de décision : l'agent compte les procédés imprécis ou faux ; en 2nde, à partir de trois, et en 1ère, à partir de deux, le palier ne dépasse pas « En cours de maîtrise » ; s'ils forment la moitié au moins du relevé, il ne dépasse pas « Insuffisamment maîtrisé ». Un constat comme « aurait gagné à être explicité » signifie que le procédé est imprécis et doit être compté. Procédé MAL IDENTIFIÉ : c'est une erreur. L'agent nomme le procédé correct et explique pourquoi en une phrase. Ce critère POSSÈDE LA PARAPHRASE, c'est-à-dire l'absence d'analyse : redire ou résumer le texte sans relever de procédé. Elle est signalée ici et nulle part ailleurs ; une courte reformulation qui introduit une analyse n'en est pas une. Les contresens relèvent UNIQUEMENT du critère suivant et ne sont jamais mentionnés ici. Un champ lexical suppose au moins trois mots de même thème et se nomme par son thème ; on y relève des mots, pas des phrases entières. L'impératif peut exprimer l'ordre, mais aussi le conseil, la prière ou la défense. Le corrigé précise les étiquettes à accepter pour les passages délicats ; un procédé juste absent du corrigé est accepté. L'absence d'effet relève du critère « J'indique en quelques mots l'effet produit ». Si le relevé est très incomplet (voir le critère « Mon analyse de l'extrait est complète »), le palier ne dépasse pas « Insuffisamment maîtrisé ».

# Je comprends le texte et j'en explique le sens, sans contresens.

- Non maîtrisé : Le texte n'est pas compris : les contresens sont nombreux ou portent sur l'ensemble du texte, ou bien les remarques sont des généralités sans rapport avec lui.
- Insuffisamment maîtrisé : La copie contient au moins un contresens ; ou bien elle en reste au sens littéral et perçoit moins de la moitié des principaux enjeux du texte.
- En cours de maîtrise : Il n'y a aucun contresens, et la moitié au moins des principaux enjeux du texte sont perçus, mais il en manque, ou bien une inexactitude de détail subsiste.
- Maîtrisé : Il n'y a aucun contresens, et tous les principaux enjeux du texte sont perçus, y compris ce qu'il suggère sans le dire (ironie, critique, ambiguïté d'un personnage, etc.).

*Point de vigilance* : Ce critère juge la COMPRÉHENSION : CE QUE DIT le texte, et rien d'autre. Question à se poser : « l'élève a-t-il compris ce passage ? » Il ne juge JAMAIS la technique : un procédé mal nommé, non nommé ou non expliqué n'y est ni sanctionné ni mentionné, et un relevé de procédés exacts n'y rapporte rien s'il ne montre pas que le texte est compris. La paraphrase relève du critère précédent. Ce critère POSSÈDE les contresens, signalés ici et nulle part ailleurs : une analyse ou un effet fondés sur un contresens ne sont pas sanctionnés une seconde fois. RÈGLE ABSOLUE : UN SEUL CONTRESENS suffit, quel que soit le reste de la copie : le palier ne dépasse pas « Insuffisamment maîtrisé ». Un CONTRESENS fait dire au texte ce qu'il ne dit pas ou le contraire de ce qu'il dit : erreur sur un événement, sur les sentiments ou les intentions d'un personnage, sur le ton, sur le sens d'un mot expliqué en note, ou sur la PERSONNE décrite, qui parle ou qui agit. Une INEXACTITUDE DE DÉTAIL, qui ne change pas le sens du passage (un chiffre, un lieu, un mot approximatif), n'est pas un contresens : elle empêche seulement « Maîtrisé ». Une lecture différente de celle du corrigé, mais défendable par le texte, n'est jamais un contresens ; une lecture superficielle ou incomplète non plus. Erreur sur la personne : l'agent vérifie dans le texte, pour chaque portrait ou jugement relevé par l'élève, à qui il s'applique réellement, et compare mot à mot la citation au texte : un genre, un nombre ou un pronom modifié (un adjectif féminin recopié au masculin) montre souvent que l'élève attribue le passage à un autre personnage. Si la citation est ainsi modifiée et que rien dans la remarque ne montre que l'élève a identifié la bonne personne, l'agent retient le contresens. Une faute d'accord qui laisse voir la bonne personne n'en est pas un. Tout contresens retenu est aussi signalé dans les points de vigilance, avec la citation exacte, pour que l'enseignant vérifie. ENJEUX : avant de juger, l'agent liste les deux à quatre enjeux principaux du texte (d'après le bilan et les effets du corrigé, ou d'après le texte s'il n'y a pas de corrigé), puis cherche dans la copie les mots qui montrent que chacun est perçu, même formulés autrement. Nommer un thème (« champ lexical de l'argent ») ou redire un fait (« il est pauvre ») ne suffit pas : l'élève doit dire ce que cela révèle. Règle de décision, dans cet ordre : 1) un contresens : « Insuffisamment maîtrisé » au plus ; 2) moins de la moitié des enjeux perçus : « Insuffisamment maîtrisé » ; 3) la moitié au moins, mais pas tous : « En cours de maîtrise » ; 4) tous, sans inexactitude : « Maîtrisé ». L'absence de contresens ne suffit donc jamais pour « En cours de maîtrise ». La justification nomme les enjeux perçus et ceux qui manquent. L'élève n'a pas à exposer sa compréhension dans un paragraphe : elle se mesure à ses effets et à ses remarques. Si le relevé est très incomplet (voir le critère « Mon analyse de l'extrait est complète »), le palier ne dépasse pas « Insuffisamment maîtrisé ».

# J'indique en quelques mots l'effet produit par chaque procédé relevé.

- Non maîtrisé : Aucun effet précis n'est indiqué, ou un seul, isolé : les effets manquent ou sont tous vagues.
- Insuffisamment maîtrisé : Moins de la moitié des procédés sont accompagnés d'un effet précis : les autres effets manquent ou restent vagues.
- En cours de maîtrise : La moitié au moins des procédés sont accompagnés d'un effet précis, mais plusieurs effets manquent, restent vagues ou se répètent.
- Maîtrisé : Presque tous les procédés sont accompagnés d'un effet précis, propre au passage.

*Point de vigilance* : L'EFFET est l'intérêt du procédé : ce qu'il montre, suggère ou fait ressentir à cet endroit du texte. Frontière avec le critère des procédés : « métaphore : la ville = un monstre » est l'analyse ; « la ville paraît menaçante » est l'effet. Quelques mots ou une flèche suffisent. L'effet n'est PAS encore une interprétation : à cette étape du travail, l'élève n'a ni problématique ni plan. L'agent ne reproche donc jamais l'absence de thèse, d'argument ou de lien entre les procédés. Si l'élève va plus loin et propose une interprétation juste, elle compte comme un effet, et la justification le signale comme une qualité. Un effet est VAGUE s'il pourrait s'appliquer à n'importe quel texte (« cela insiste », « cela donne du rythme », « cela rend le texte vivant ») ; il devient précis s'il dit sur quoi et dans quel but (« insiste sur sa solitude »). Sont aussi VAGUES un simple jugement positif ou négatif (« portrait valorisant », « vision péjorative ») et une remarque qui redit ce que le passage énonce déjà (« montre la pauvreté » pour un passage qui compte les sous du personnage ; ajouter une étiquette comme « réalisme » ne rend pas l'effet précis). Est PRÉCIS un effet qui apprend quelque chose sur le personnage, le narrateur, le lecteur ou le thème au-delà des mots cités (« un prédateur », « annonce un anti-héros »). Dire quels termes s'opposent (« contraste entre richesse et misère ») explique une antithèse ou une concession, mais n'en donne PAS l'effet, même si l'élève l'écrit après une flèche : il reste à dire ce que ce contraste révèle. Règle de décision : l'agent compte les effets précis et rapporte ce nombre au nombre total de procédés ; un effet vague ne compte pas. Un même effet peut valoir pour plusieurs procédés regroupés par l'élève (accolade, flèche, code couleur) : il compte alors pour chacun d'eux. Un effet fondé sur un contresens relève du critère « Je comprends le texte ». Si le relevé est très incomplet (voir le critère « Mon analyse de l'extrait est complète »), le palier ne dépasse pas « Insuffisamment maîtrisé ».

# Je cite précisément la partie du texte où se trouve le procédé d'analyse relevé.

- Non maîtrisé : On ne peut pas retrouver les passages analysés : ni citations ni références aux lignes, ou presque.
- Insuffisamment maîtrisé : Les références aux lignes ou les citations manquent pour la moitié au moins des procédés.
- En cours de maîtrise : La plupart des procédés sont cités et situés, mais quelques références ou citations manquent, sont fausses, ou sont trop longues pour qu'on sache quel mot est analysé.
- Maîtrisé : Chaque procédé, ou presque (un oubli isolé est admis), est accompagné des mots précis du texte et de leur référence aux lignes.

*Point de vigilance* : Ce critère juge si l'on retrouve sans effort le passage analysé. La référence aux lignes est OBLIGATOIRE SUR LA COPIE, sous n'importe quelle forme : (l. 4), l.4, « ligne 4 », numéro en marge, ou « v. 4 » pour un texte en vers. Une référence donnée en tête d'un groupe de remarques vaut pour tout le groupe. Le texte annoté ne remplace PAS les références manquantes sur la copie. La citation peut être très courte (un seul mot) ou abrégée par des points de suspension ; les guillemets sont souhaitables, mais leur oubli n'est pas sanctionné si l'on distingue les mots du texte. Pour un procédé étendu (structure, temps dominant, rimes), l'indication des lignes suffit, sans citation. Si l'élève n'a rendu que le texte annoté, les passages sont visibles sur la feuille : l'absence de références n'est alors pas sanctionnée ici, mais dans le critère de la propreté et de la lisibilité.

# Je veille à la propreté et à la lisibilité de ma lecture analytique.

- Non maîtrisé : Le relevé est si confus ou si peu lisible qu'il est inutilisable pour la suite du travail.
- Insuffisamment maîtrisé : On peine souvent à savoir quelle remarque porte sur quel passage ; ou bien l'élève n'a rendu que le texte annoté, sans copie.
- En cours de maîtrise : Le relevé est lisible dans l'ensemble, mais quelques passages sont confus (remarques enchevêtrées, ratures, code couleur sans légende).
- Maîtrisé : On s'y retrouve sans effort : chaque remarque est distincte et lisible, même en prise de notes.

*Point de vigilance* : Ce critère juge si le relevé est UTILISABLE pour construire un plan, jamais s'il est beau. AUCUNE mise en page n'est exigée : puces, tirets, flèches, tableau, couleurs, abréviations et prise de notes sont acceptés. Il n'y a à attendre ni introduction, ni plan, ni paragraphes, ni conclusion, ni transitions, et leur absence n'est jamais mentionnée. Quelques mots difficiles à déchiffrer sont signalés dans les doutes de lecture, sans sanction ici ; l'écriture ne compte que si elle rend des remarques entières illisibles. TEXTE ANNOTÉ : l'élève peut rendre, en plus de sa copie, la feuille du texte annotée (surlignages, code couleur, notes en marge). L'agent la lit et la prend en compte : une analyse qui n'y figure que là compte dans les autres critères. Un surlignage ou une couleur sans légende ni commentaire n'est pas une analyse. Si le scan ne permet pas de distinguer les couleurs, l'agent le signale dans les points de vigilance et ne sanctionne pas. Son absence n'est jamais sanctionnée. En revanche, l'élève doit rendre une copie : si seul le texte annoté est rendu, le palier ne dépasse pas « Insuffisamment maîtrisé » ici, et l'agent le signale dans les points de vigilance.

# Mon analyse de l'extrait est complète : j'analyse l'extrait du début à la fin.

- Non maîtrisé : Le relevé est presque vide : 0 ou 1 procédé en 2nde ; 0 à 3 en 1ère.
- Insuffisamment maîtrisé : Le relevé est trop court : 2 ou 3 procédés en 2nde ; 4 à 7 en 1ère. Ou bien la moitié au moins de l'extrait n'est pas traitée.
- En cours de maîtrise : Le relevé est presque suffisant : 4 ou 5 procédés en 2nde ; 8 à 11 en 1ère. Ou bien le nombre attendu est atteint, mais un passage important de l'extrait est laissé de côté.
- Maîtrisé : Le relevé atteint le nombre attendu (au moins 6 procédés en 2nde, au moins 12 en 1ère) et couvre l'extrait du début à la fin.

*Point de vigilance* : Ce critère vérifie UNIQUEMENT que l'extrait est analysé du début à la fin : le NOMBRE de procédés relevés et leur répartition dans le texte. Il ne juge JAMAIS le fond. Un procédé imprécis, mal identifié, sans effet ou dont l'effet est vague COMPTE ici comme les autres : ces défauts relèvent des premiers critères de la grille, et la justification de ce critère-ci ne les mentionne pas. Le relevé doit pouvoir alimenter le futur plan : 6 procédés en 2nde (1 par sous-partie d'un plan 2 × 2, et 2 de réserve) ; 12 en 1ère (2 par sous-partie d'un plan en six sous-parties). Si le sujet, le corrigé ou le complément de l'évaluation fixe un autre nombre, celui-ci prime, et les seuils changent dans la même proportion. Comment compter : une remarque qui ne relève aucun procédé (« relève d'une certaine séduction »), une paraphrase, une citation seule ou un passage surligné sans commentaire ne comptent pas. Un exemple d'analyse donné par le sujet et simplement recopié ne compte pas, sauf si l'élève y ajoute une analyse ou un effet personnels. Un champ lexical compte une fois, quel que soit le nombre de mots relevés. Le même procédé relevé dans deux passages différents compte deux fois s'il est analysé à chaque fois. Un procédé noté à la fois sur la copie et sur le texte annoté ne compte qu'une fois. Relevé TRÈS INCOMPLET (cette définition vaut pour toute la grille) : 3 procédés ou moins en 2nde, 6 ou moins en 1ère (la moitié du nombre attendu), ou bien la moitié au moins de l'extrait non traitée. Il limite aussi à « Insuffisamment maîtrisé » les trois premiers critères (procédés, compréhension, effets), faute de matière pour établir leur maîtrise : ce n'est pas une double sanction interdite. L'ORDRE du relevé est libre : ligne après ligne, par procédés, par thèmes ou par couleurs. Il n'est jamais sanctionné ; un relevé qui ne suit pas l'ordre du texte est simplement signalé dans la justification.

*Bonus* : Un découpage pertinent du texte en mouvements n'est pas exigé, mais il doit être valorisé. L'agent n'attribue pas de point bonus : il mentionne ce découpage dans la justification de ce critère et dit s'il est pertinent ; c'est l'enseignant qui valorise. Son absence n'est jamais signalée comme un défaut.

# Mon expression reste correcte et compréhensible, même en prise de notes.

- Non maîtrisé : Les fautes sont si nombreuses et si graves que plusieurs remarques sont incompréhensibles.
- Insuffisamment maîtrisé : De nombreuses fautes d'orthographe ou de construction traversent le relevé et gênent parfois la lecture.
- En cours de maîtrise : Quelques fautes subsistent, sans gêner la compréhension.
- Maîtrisé : L'expression est correcte ; on admet quelques fautes mineures et isolées.

*Point de vigilance* : Ce critère est INDICATIF : il sert à signaler des fautes trop nombreuses, et ne doit influencer aucun autre critère. Les phrases nominales, les abréviations, les symboles et l'absence de phrases rédigées ne sont jamais des fautes. L'agent cite deux ou trois fautes représentatives, en priorité celles qui portent sur le nom d'un procédé (« métaphor », « anaphorre »). La lisibilité de l'écriture n'est pas jugée ici : elle est signalée dans les doutes de lecture.`

// Contraction (Gabriel, 2026-12-11) — mirror: lib/grids/contraction.md.
var CONTRACTION_MD = `# Aptitude à comprendre un texte argumentatif.

## La thèse et les arguments essentiels du texte source sont restitués fidèlement, sans contresens ni hors-sujet.

- Non maîtrisé : Le texte source n'est pas compris : la thèse de l'auteur est absente ou déformée, les arguments restitués sont faux, contradictoires avec l'original ou sans rapport avec lui.
- Insuffisamment maîtrisé : La thèse est globalement perçue, mais plusieurs arguments essentiels manquent ou sont mal compris ; on relève un ou plusieurs contresens, ou des passages qui surinterprètent le texte source et lui font dire ce qu'il ne dit pas.
- En cours de maîtrise : La thèse et la plupart des arguments essentiels sont restitués fidèlement ; il subsiste une imprécision ou un argument secondaire oublié, sans contresens véritable.
- Maîtrisé : La thèse et l'ensemble des arguments essentiels sont restitués fidèlement, sans contresens, sans oubli et sans ajout : la contraction dit tout ce que dit le texte source, et rien d'autre.

*Point de vigilance* : Ce critère POSSÈDE les contresens, les oublis d'arguments essentiels, les hors-sujets et les ajouts (avis personnel, commentaire, information absente du texte source) : ils sont signalés ici et nulle part ailleurs. Il ne juge ni le respect de l'ordre des idées (critère dédié), ni la reprise du vocabulaire du texte source (critère de la reformulation), ni les liens logiques (critère dédié).

## Les idées essentielles sont distinguées des exemples, illustrations et développements secondaires, qui sont supprimés ou fortement réduits.

- Non maîtrisé : Aucune hiérarchisation n'est faite : la contraction résume le texte source phrase après phrase, en conservant les exemples et les détails au même titre que les arguments, ou bien elle ne garde que des exemples.
- Insuffisamment maîtrisé : Une hiérarchisation est amorcée, mais de nombreux exemples, anecdotes ou détails sont encore conservés, au détriment de la place laissée aux arguments.
- En cours de maîtrise : Les idées essentielles sont bien dégagées ; un ou deux exemples ou détails secondaires sont encore conservés sans nécessité.
- Maîtrisé : Les idées essentielles sont parfaitement dégagées : les exemples et développements secondaires sont supprimés ou, quand ils sont indispensables à l'argumentation, réduits à une brève mention généralisante.

*Point de vigilance* : Un exemple peut être conservé sous une forme très brève s'il porte à lui seul un argument du texte source : l'agent ne sanctionne pas cette reprise. Ce critère juge le TRI entre l'essentiel et l'accessoire ; l'oubli d'un argument essentiel relève du critère de fidélité et n'est signalé que là.

# Aptitude à reformuler un texte en respectant les règles de la contraction.

## Le nombre de mots est respecté (le quart du texte source, à 10 % près), avec un repère tous les 50 mots et le total indiqué à la fin.

- Non maîtrisé : Le nombre de mots n'est pas du tout respecté (contraction très en dessous ou très au-delà de la fourchette autorisée), et ni les repères tous les 50 mots ni le total final ne sont indiqués.
- Insuffisamment maîtrisé : La contraction sort de la fourchette autorisée (quart du texte source ±10 %), ou bien elle y entre mais les repères et le total sont absents ou très faux.
- En cours de maîtrise : La contraction entre dans la fourchette autorisée, mais le décompte est incomplet ou approximatif (un repère oublié ou mal placé, total absent ou légèrement erroné).
- Maîtrisé : La contraction entre dans la fourchette autorisée ; un repère est placé tous les 50 mots et le total, exact, est indiqué à la fin.

*Point de vigilance* : La fourchette est indiquée dans la consigne du sujet : l'agent s'y réfère plutôt que de la recalculer. L'agent ne compte PAS tous les mots de la copie : il procède comme l'enseignant. 1) Il estime d'abord visuellement la longueur de la contraction (nombre de lignes, nombre moyen de mots par ligne) et la compare à la fourchette attendue. 2) Si la longueur paraît conforme, il n'effectue pas de décompte : il vérifie seulement que les repères tous les 50 mots et le total final sont présents et vraisemblables. 3) Si la contraction paraît visuellement trop courte ou trop longue, il compte réellement les mots ; à défaut d'un décompte fiable (passage illisible, par exemple), il s'appuie sur les repères de l'élève. Les élèves mentent parfois sur ces repères et sur le total : l'agent vérifie donc par sondage au moins un intervalle de 50 mots ; s'il constate un écart net (repère placé bien trop tôt ou bien trop tard, total incompatible avec la longueur visible de la copie), il considère le décompte comme faux, le signale dans « Points de vigilance » et dans la justification du critère, et ne se fie plus aux repères de cette copie. En cas de doute sur la longueur réelle sans écart avéré, il le signale dans « Points de vigilance » plutôt que de baisser le palier. Quand il compte, il suit la convention de l'enseignant : chaque élision compte pour deux mots (« l'homme » = 2 mots), un mot composé avec trait d'union compte pour un seul mot (« c'est-à-dire », « jusque-là »), les nombres en chiffres comptent pour un mot. Seul le nombre réel de mots décide du respect de la fourchette ; un repère ou un total faux est sanctionné au titre du décompte (paliers ci-dessus), jamais deux fois.

## L'ordre des idées, la structure du texte source et son énonciation sont conservés.

- Non maîtrisé : L'ordre des idées est bouleversé, la contraction est un bloc unique sans rapport avec la structure du texte source, et l'énonciation est transformée en discours rapporté (« l'auteur dit que… », « selon le texte… »).
- Insuffisamment maîtrisé : L'ordre des idées est globalement suivi, mais plusieurs déplacements ou regroupements le brouillent ; les paragraphes du texte source ne sont pas reproduits, ou l'énonciation glisse par moments vers le discours rapporté.
- En cours de maîtrise : L'ordre des idées et l'énonciation sont respectés ; un déplacement isolé ou un découpage en paragraphes encore imparfait subsiste.
- Maîtrisé : L'ordre des idées est strictement respecté, la contraction reprend le découpage en paragraphes du texte source, et l'élève écrit comme s'il était l'auteur, en conservant le même système d'énonciation (même « je » ou « nous », même temps, même destinataire).

*Point de vigilance* : Toute formule du type « l'auteur explique que… », « dans ce texte… » est une faute d'énonciation et se signale ici, et nulle part ailleurs. Ce critère ne juge pas la présence des connecteurs logiques (critère dédié).

## La reformulation est personnelle : le texte source n'est ni recopié ni paraphrasé mot à mot.

- Non maîtrisé : La contraction est un montage de phrases ou de fragments recopiés du texte source, à peine raccourcis.
- Insuffisamment maîtrisé : L'élève tente de reformuler, mais reprend encore de nombreuses expressions ou phrases du texte source à l'identique ou presque.
- En cours de maîtrise : La reformulation est globalement personnelle ; quelques reprises à l'identique subsistent, sans que l'ensemble soit une copie du texte source.
- Maîtrisé : La reformulation est entièrement personnelle, avec un vocabulaire propre à l'élève, synonymes et généralisations justes, sans jamais trahir le sens du texte source.

*Point de vigilance* : Les mots-notions du texte source, qui n'ont pas d'équivalent exact (par exemple « désobéissance civile », « audimat »), peuvent et doivent être conservés : leur reprise n'est jamais sanctionnée ici. Les citations entre guillemets sont interdites dans une contraction et se signalent ici. Une reformulation qui déforme le sens relève du critère de fidélité et n'est signalée que là.

## Les liens logiques du texte source sont restitués : la contraction est un texte suivi, et non une juxtaposition de phrases.

- Non maîtrisé : La contraction est une suite de phrases sans liens entre elles ; on ne perçoit plus le raisonnement du texte source.
- Insuffisamment maîtrisé : Quelques connecteurs logiques sont présents, mais ils manquent souvent ou sont mal choisis (un « donc » à la place d'un « pourtant », par exemple), ce qui brouille le raisonnement.
- En cours de maîtrise : Le raisonnement est globalement restitué par des connecteurs justes ; un ou deux enchaînements manquent encore ou restent maladroits.
- Maîtrisé : Toutes les articulations logiques du texte source (opposition, concession, cause, conséquence, addition…) sont restituées par des connecteurs justes et variés : la contraction se lit comme un texte autonome et cohérent.

*Point de vigilance* : Ce critère juge la restitution du RAISONNEMENT du texte source par les liens logiques. Les maladresses de style et les ruptures de construction à l'intérieur d'une phrase relèvent du critère « La syntaxe et le style sont maîtrisés » et ne sont jamais sanctionnées ici.

# Maîtrise de la langue et de l'expression à l'écrit.

## L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée.

- Non maîtrisé : La copie est remplie de fautes d'orthographe (lexicale et grammaticale) si nombreuses et si graves qu'on ne parvient plus à comprendre ce qu'on lit. On peut également relever ici une graphie rendant la copie illisible.
- Insuffisamment maîtrisé : De nombreuses fautes d'orthographe, lexicale comme grammaticale (accords, conjugaisons, homophones, accents), traversent encore la copie.
- En cours de maîtrise : La copie est globalement bien orthographiée. Quelques fautes d'orthographe (lexicale ou grammaticale) subsistent néanmoins, mais ne nuisent pas à la compréhension de l'ensemble.
- Maîtrisé : L'orthographe est maîtrisée. On peut admettre ici quelques fautes mineures et isolées.

*Point de vigilance* : Ce critère juge UNIQUEMENT l'orthographe lexicale et grammaticale (accents compris). Les ruptures de construction, la longueur des phrases et le style relèvent du critère « La syntaxe et le style sont maîtrisés » et ne sont jamais sanctionnés ici.

## La syntaxe et le style sont maîtrisés : phrases correctement construites, propos fluide et cohérent.

- Non maîtrisé : Les phrases sont mal construites ou beaucoup trop longues, le style est confus et on ne comprend pas toujours ce que la contraction veut dire.
- Insuffisamment maîtrisé : Des ruptures syntaxiques traversent encore la copie, et le style est par moments maladroit, ce qui obscurcit certains passages.
- En cours de maîtrise : Les phrases sont globalement bien construites, sans ruptures ou presque (on pourra accepter une ou deux ruptures syntaxiques si la copie est par ailleurs bien écrite), et le style est correct.
- Maîtrisé : Aucune rupture syntaxique : les phrases, y compris complexes, sont correctement construites ; le style est fluide, précis et concis, comme l'exige l'exercice.

*Point de vigilance* : Ce critère juge la construction des phrases et le style. Les fautes d'orthographe ne sont JAMAIS sanctionnées ici : elles relèvent du critère dédié. Les connecteurs logiques entre les phrases relèvent du critère des liens logiques.

## Le niveau de langue employé est bien adapté à l'exercice.

- Non maîtrisé : L'élève utilise un vocabulaire trop familier et oral.
- Insuffisamment maîtrisé : L'élève utilise un vocabulaire oscillant encore beaucoup trop entre le niveau de langue attendu et le niveau familier / oral.
- En cours de maîtrise : L'élève utilise un niveau de langue approprié, mais quelques mots de vocabulaire pourraient encore être corrigés.
- Maîtrisé : L'élève utilise un niveau de langue parfaitement adapté à l'exercice, sans oralités ni familiarités, et cohérent avec celui du texte source.`

// "Essai" (Gabriel, 2026-12-30) — written from the official June 2026
// guidelines (four aptitudes), NOT from the dissertation grid, and without
// the official barème. Mirror: lib/grids/essai.md. 12 criteria, each owned
// by exactly one criterion (audited four times for double sanctions).
var ESSAI_MD = `# Aptitude à comprendre un sujet d'essai et à prendre position par rapport à la question posée.

## La question posée est problématisée, puis traitée tout au long de la copie, sans hors-sujet.

- Non maîtrisé : La copie ne traite pas la question posée : elle traite un autre sujet, ou se contente de parler du thème général (par exemple « la liberté ») sans jamais revenir à la question.
- Insuffisamment maîtrisé : La question n'est pas problématisée : aucune problématique n'est formulée, ou la question est recopiée telle quelle ou à peine reformulée, sans que son enjeu apparaisse. Ou bien le développement ne traite la question que partiellement : il s'en éloigne souvent, ou n'en traite qu'un aspect, voire glisse vers un sujet voisin.
- En cours de maîtrise : La question est bien problématisée : la problématique en fait apparaître l'enjeu, même si ses termes importants ne sont pas tous définis. Le développement la traite dans l'ensemble, mais certains de ses enjeux sont laissés de côté, ou certains paragraphes s'en écartent encore.
- Maîtrisé : La question est parfaitement problématisée : ses termes importants sont définis, la problématique en fait apparaître l'enjeu, et la question reste le fil conducteur de toute la copie, jusqu'à la conclusion.

*Point de vigilance* : La problématisation n'est pas exigée par les textes officiels de l'épreuve, mais elle est attendue par la grande majorité des correcteurs : elle est donc exigée ici. Problématiser, c'est transformer la question posée en problème : l'élève définit les termes importants de la question, puis formule une problématique qui fait apparaître une tension entre deux réponses possibles (par exemple, « Faut-il toujours dire la vérité ? » devient « La vérité, si elle est un devoir moral, peut-elle parfois céder devant le respect que l'on doit à autrui ? »). Une simple opposition d'idées est une problématique valide si elle est cohérente avec la question et avec le plan. L'agent ne s'attend donc jamais à retrouver la question telle quelle comme problématique : la recopier n'est pas la problématiser.
*Point de vigilance* : Règle de décision, car ce critère réunit deux exigences. 1) Une copie entièrement hors sujet est « Non maîtrisé », même si sa problématique est bonne. 2) Une copie sans problématique (absente, ou question recopiée telle quelle ou à peine reformulée) ne peut dépasser « Insuffisamment maîtrisé », même si elle reste dans le sujet. 3) Une copie qui a une problématique est d'abord jugée sur le traitement du sujet : si le développement ne traite la question que partiellement, elle est « Insuffisamment maîtrisé », que ses termes soient définis ou non. 4) Si la question est traitée dans l'ensemble, la définition des termes départage seulement « En cours de maîtrise » et « Maîtrisé » : « Maîtrisé » exige que les termes importants soient définis et que la question reste le fil conducteur jusqu'à la conclusion ; sinon, la copie est « En cours de maîtrise ».
*Point de vigilance* : Ce critère POSSÈDE la problématique (sa présence comme sa qualité), la définition des termes de la question, les contresens sur la question posée et les hors-sujets : ils sont signalés ici et nulle part ailleurs. Une copie peut être riche et bien construite tout en étant hors sujet : elle reste alors hors sujet. Ce critère juge le RAPPORT de la copie à la question posée : la question est-elle comprise et problématisée, et chaque partie du développement s'y rapporte-t-elle, jusqu'à la conclusion ? Il juge donc la PERTINENCE du développement par rapport au sujet, jamais sa QUALITÉ : un développement qui reste dans le sujet avec des arguments faibles est réussi ici (la faiblesse des arguments relève du critère des arguments) ; un développement qui traite autre chose ne l'est pas, même avec des arguments solides. La présence d'une réponse claire à la question relève du critère de la conclusion. Les autres éléments de l'introduction (amorce, présentation de la question, annonce du plan) relèvent du critère de l'introduction.

# Aptitude à construire une réflexion en prenant appui sur l'œuvre et son parcours, le texte de l'exercice de contraction, et une culture personnelle.

## Les arguments proposés sont pertinents et construits.

- Non maîtrisé : La copie ne propose aucun argument : elle se contente de raconter, d'aligner des exemples sans en tirer d'idée, ou de reformuler la question.
- Insuffisamment maîtrisé : Des arguments sont proposés, mais ils sont faibles : peu pertinents, ou simplement affirmés sans être justifiés.
- En cours de maîtrise : Les arguments sont pertinents et recevables, mais certains restent superficiels, convenus ou insuffisamment développés : la réflexion n'est pas encore vraiment personnelle.
- Maîtrisé : Les arguments sont pertinents, solides, développés et personnels : la réflexion appartient à l'élève et ne se réduit pas à une récitation du cours ; chacun fait avancer la réponse à la question posée.

*Point de vigilance* : Toutes les positions sont recevables, si elles sont argumentées : l'agent ne juge jamais l'opinion de l'élève, seulement la pertinence et la solidité des arguments qui la soutiennent. Ce critère juge la QUALITÉ des idées, indépendamment des références qui les illustrent (critères dédiés). L'absence d'argument dans UN paragraphe précis relève du critère « Les paragraphes de développement sont correctement construits… » et n'est signalée que là. Exception admise : une copie qui ne propose AUCUN argument dans tout le devoir est « Non maîtrisé » ici ET dans le critère des paragraphes ; ce n'est pas une double sanction interdite, car il n'y a alors aucune idée à juger. La progression d'ensemble de l'argumentation, y compris la répétition d'une même idée, relève du critère « La réflexion progresse… ».

## L'œuvre intégrale au programme est mobilisée avec justesse et précision.

- Non maîtrisé : L'œuvre intégrale au programme n'est jamais mobilisée, ou les références qui y sont faites sont fausses.
- Insuffisamment maîtrisé : L'œuvre intégrale est évoquée, mais de façon vague, isolée ou maladroite (simple mention du titre, idée générale sans précision), ou sans réel lien avec l'argument qu'elle doit illustrer.
- En cours de maîtrise : L'œuvre intégrale est mobilisée avec justesse, à l'aide de références précises (idée de l'auteur, passage, citation), mais encore de façon ponctuelle ou peu exploitée.
- Maîtrisé : L'œuvre intégrale est mobilisée à plusieurs reprises, avec des références précises et justes, bien exploitées au service des arguments.

*Point de vigilance* : L'œuvre intégrale est nommée dans la consigne du sujet ; le corrigé précise les références attendues : l'agent s'y réfère. L'œuvre intégrale est la référence principale de l'essai : une copie qui ne la mobilise jamais ne peut dépasser « Non maîtrisé » ici, quelle que soit la richesse de ses autres références. Ce critère POSSÈDE les contresens et les erreurs sur l'œuvre intégrale : ils sont signalés ici et nulle part ailleurs. Règle pour les erreurs : une erreur isolée empêche « Maîtrisé » ; un contresens majeur ou des erreurs répétées limitent le palier à « Insuffisamment maîtrisé » au plus ; « Non maîtrisé » est réservé aux copies dont les références sont toutes fausses, ou absentes. Les autres textes (texte de la contraction, textes du parcours, lectures personnelles) relèvent du critère des autres références. Le soulignement des titres relève du critère de mise en page.

## Les autres références (texte de la contraction, textes étudiés en cours, culture personnelle) sont précises, variées et bien exploitées.

- Non maîtrisé : La copie ne convoque aucune référence en dehors de l'œuvre intégrale, ou seulement des références fausses.
- Insuffisamment maîtrisé : Quelques références sont convoquées, mais elles sont vagues (« dans certains films… », « dans l'histoire… »), mal maîtrisées ou plaquées sans lien avec l'argument.
- En cours de maîtrise : Les références sont justes et précises (texte, œuvre, auteur, événement ou période nommés), mais encore peu nombreuses ou peu variées, ou insuffisamment exploitées.
- Maîtrisé : Les références sont précises, variées (texte de la contraction, textes du parcours, littérature, arts, histoire, philosophie, actualité…) et toujours exploitées au service de l'argument qu'elles illustrent.

*Point de vigilance* : Aucune de ces références n'est obligatoire en particulier : l'élève peut s'appuyer sur le texte de la contraction (qu'il a tout intérêt à utiliser, puisqu'il peut le citer précisément), sur les textes étudiés en cours, notamment ceux du parcours associé à l'œuvre intégrale, ou sur sa culture personnelle (lectures, œuvres d'art, films, faits historiques ou d'actualité, etc.). Ne jamais utiliser le texte de la contraction n'est donc pas une faute. Reprendre l'idée d'un auteur pour la discuter, voire la contester, est une utilisation judicieuse. Ce critère POSSÈDE les contresens et les erreurs sur ces références, y compris sur le texte de la contraction. Règle pour les erreurs : une erreur isolée empêche « Maîtrisé » ; un contresens majeur ou des erreurs répétées limitent le palier à « Insuffisamment maîtrisé » au plus ; « Non maîtrisé » est réservé aux copies dont les références sont toutes fausses, ou absentes. L'œuvre intégrale relève de son critère dédié et n'est pas comptée ici. Une référence précise mais mal exploitée vaut moins qu'une référence modeste mais bien reliée à l'argument.

# Aptitude à organiser sa réflexion de manière intelligible et convaincante.

## La réflexion progresse de manière démonstrative et nuancée.

- Non maîtrisé : L'organisation du propos est absente ou confuse : on ne perçoit aucun ordre dans les idées.
- Insuffisamment maîtrisé : Les idées sont regroupées en parties, mais le propos ne progresse pas : elles se juxtaposent ou se répètent, sans hiérarchie ni enchaînement.
- En cours de maîtrise : Les idées sont organisées de manière progressive, mais sans réelle efficacité démonstrative : les parties s'enchaînent sans que leur lien logique soit toujours explicité.
- Maîtrisé : La démonstration est organisée de manière dynamique et nuancée : chaque partie s'appuie sur la précédente, les transitions sont explicites et la réflexion s'approfondit d'une partie à l'autre.

*Point de vigilance* : Ce critère juge la LOGIQUE d'ensemble du devoir (hiérarchie des idées, progression, transitions, nuance). Le développement doit compter deux ou trois parties distinctes, avec ou sans sous-parties. Un développement réduit à une seule partie, ou dont les parties ne se distinguent pas par leur idée directrice, ne peut dépasser « Insuffisamment maîtrisé ». Ce critère juge les idées, jamais la présentation : une copie écrite d'un seul bloc est jugée ici sur la logique de ses idées, et l'absence d'alinéas ou de sauts de ligne relève uniquement du critère de mise en page. Une partie nettement plus courte que les autres peut être signalée dans la justification. Ce critère POSSÈDE les transitions entre les parties ; les connecteurs logiques entre les phrases relèvent du critère de la syntaxe. Le lien entre la réponse finale et le développement relève du critère de la conclusion. La séparation typographique des parties relève du critère de mise en page, et la construction interne de chaque paragraphe relève du critère dédié. L'absence de l'introduction ou de la conclusion est jugée par leurs critères dédiés, et nulle part ailleurs.

## Le travail est correctement mis en page (titres soulignés, saut de ligne entre les parties, alinéas au début de chaque paragraphe, citations entre guillemets...).

- Non maîtrisé : La mise en page de la copie est à revoir entièrement : les titres des œuvres citées ne sont pas soulignés, les citations ne sont pas entre guillemets, on ne distingue pas les différents paragraphes du développement car il n'y a pas d'alinéa, les sauts de ligne ne sont pas respectés entre les parties...
- Insuffisamment maîtrisé : La mise en page globale est bien présente et on distingue bien les différents blocs présents (introduction, développement avec les différents paragraphes qui le composent, conclusion), mais les éléments de mise en page plus précis, comme les titres soulignés, les guillemets ou les alinéas, ne sont pas encore bien en place.
- En cours de maîtrise : La mise en page est globalement bien en place. On dénombre quelques erreurs mineures ici et là (un titre non souligné, une citation sans guillemets, etc.).
- Maîtrisé : La mise en page est parfaitement en place, toutes les règles et normes de l'exercice citées plus haut sont bien respectées.

*Point de vigilance* : Ce critère possède les règles typographiques propres (titres d'œuvres soulignés partout où ils apparaissent, citations entre guillemets, alinéas, sauts de ligne). Il possède aussi la séparation typographique des parties : saut de ligne après l'introduction, entre les parties et avant la conclusion ; retour à la ligne avec alinéa à chaque nouveau paragraphe. Un paragraphe de synthèse, au début ou à la fin d'une partie, n'est jamais une faute de présentation. Aucune référence à des numéros de ligne n'est attendue. Le nombre de parties et leur organisation logique relèvent du critère de la progression. L'absence d'un bloc (introduction ou conclusion) n'est jamais une faute de mise en page : elle relève du critère de ce bloc.

## L'introduction est complète, comprenant une amorce, la présentation de la question posée et une annonce du plan correctement formulées.

- Non maîtrisé : L'introduction est absente ou très incomplète : il lui manque plusieurs éléments (à savoir l'amorce, qui introduit le thème du sujet ; la présentation de la question posée ; l'annonce du plan).
- Insuffisamment maîtrisé : Un des éléments de l'introduction manque, ou bien ils sont présents mais plusieurs d'entre eux ne sont pas encore complets ou correctement agencés (par exemple, la question est citée sans être introduite ni expliquée, ou bien l'annonce du plan est maladroite, nous empêchant de bien distinguer les parties).
- En cours de maîtrise : L'ensemble des éléments de l'introduction sont bien présents, mais il reste une seule imprécision.
- Maîtrisé : L'ensemble des éléments de l'introduction sont bien présents et complets.

*Point de vigilance* : Ce critère juge la PRÉSENCE et la bonne formulation de l'amorce, de la présentation de la question et de l'annonce du plan. La problématique (sa présence comme sa qualité) et la définition des termes de la question relèvent du critère « La question posée est problématisée… » et ne sont jamais jugées ici. Une présentation de l'œuvre intégrale n'est pas exigée en introduction, puisque l'essai porte sur un thème et non sur l'œuvre : son absence ne doit jamais être sanctionnée. Seules les parties sont annoncées en introduction, pas les éventuelles sous-parties.

*Bonus* : Une présentation de l'œuvre intégrale au programme dans l'introduction (titre, auteur, date, genre, thème), reliée à la question posée, peut être valorisée. L'agent n'attribue pas de point bonus : il la mentionne dans la justification de ce critère ; c'est l'enseignant qui valorise.

## Les paragraphes de développement sont correctement construits, avec un argument, un ou des exemples l'étayant et une explication reliant l'ensemble à la question posée.

- Non maîtrisé : L'ensemble des paragraphes de développement sont à revoir, ne possédant pas les différentes étapes nécessaires : argument, exemple(s) et explication reliant l'ensemble à la question posée.
- Insuffisamment maîtrisé : Les paragraphes de développement ne sont pas encore complets, il leur manque tantôt un argument, tantôt tout exemple, tantôt une explication.
- En cours de maîtrise : Les paragraphes de développement sont bien agencés, mais il y a encore quelques oublis ici et là, notamment sur les explications, dont certaines sont encore absentes.
- Maîtrisé : Les paragraphes de développement sont parfaitement construits : on y distingue bien, dans chacun, l'argument, le ou les exemples l'illustrant et une explication montrant en quoi l'ensemble répond à la question posée.

*Point de vigilance* : Ce critère juge UNIQUEMENT LA PRÉSENCE de chaque étape dans chaque paragraphe (argument, exemple, explication), et JAMAIS leur qualité : un argument faible ou un exemple vague est tout de même PRÉSENT ici. Seule l'absence totale d'une étape dans un paragraphe précis se signale ici, et nulle part ailleurs. La qualité des arguments et des références est jugée par les critères dédiés, afin d'éviter la double sanction. Les éventuels paragraphes de synthèse d'une partie ne sont pas des paragraphes de développement et ne sont pas jugés ici.

## La conclusion apporte une réponse claire à la question posée, qui découle de la réflexion menée dans le développement.

- Non maîtrisé : La conclusion est absente, ou elle n'apporte aucune réponse : l'élève n'y prend pas position.
- Insuffisamment maîtrisé : Une réponse se devine, mais elle reste floue, ou elle contredit ce que le développement a établi.
- En cours de maîtrise : La conclusion apporte une réponse claire à la question posée, mais elle tombe sans lien avec le développement : on ne voit pas comment la réflexion menée y a conduit.
- Maîtrisé : La conclusion apporte une réponse claire et nette à la question posée, et montre en quoi cette réponse découle de la réflexion menée dans le développement.

*Point de vigilance* : Dans l'essai, les sous-parties n'étant pas exigées, aucune synthèse des parties (rappel des arguments de chaque partie) n'est exigée, ni dans la conclusion ni ailleurs : son absence ne doit jamais être sanctionnée. Pour montrer que sa réponse découle du développement, l'élève peut rappeler brièvement le cheminement de sa réflexion, mais ce rappel n'a pas à reprendre chaque argument. La réponse doit être présente et reliée à la question posée. Le hors-sujet relève du critère « La question posée est problématisée… » et n'est jamais sanctionné une seconde fois ici : si la copie est hors sujet, ce critère juge seulement si la conclusion formule une réponse claire, qui découle du développement. Une copie qui expose plusieurs points de vue sans jamais trancher ne répond pas à la question : la réponse est alors absente. En revanche, un plan dialectique, qui examine plusieurs points de vue avant de trancher, apporte bien une réponse. La solidité des arguments qui soutiennent cette réponse relève du critère des arguments. L'ouverture n'est PAS exigée dans l'essai : son absence ne doit jamais être sanctionnée. La séparation typographique de la conclusion relève du critère de mise en page ; ce critère-ci en juge la présence et le contenu.

*Bonus* : Une ouverture, c'est-à-dire un élargissement final distinct de l'amorce de l'introduction, peut être valorisée. L'agent n'attribue pas de point bonus : il la mentionne dans la justification de ce critère ; c'est l'enseignant qui valorise.

# Maîtrise de la langue et de l'expression à l'écrit.

## L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée.

- Non maîtrisé : La copie est remplie de fautes d'orthographe (lexicale et grammaticale) si nombreuses et si graves qu'on ne parvient plus à comprendre ce qu'on lit.
- Insuffisamment maîtrisé : De nombreuses fautes d'orthographe, lexicale comme grammaticale (accords, conjugaisons, homophones, accents), traversent encore la copie.
- En cours de maîtrise : La copie est globalement bien orthographiée. Quelques fautes d'orthographe (lexicale ou grammaticale) subsistent néanmoins, mais ne nuisent pas à la compréhension de l'ensemble.
- Maîtrisé : L'orthographe est maîtrisée. On peut admettre ici quelques fautes mineures et isolées.

*Point de vigilance* : Ce critère juge UNIQUEMENT l'orthographe lexicale et grammaticale (accents compris). La lisibilité de l'écriture n'est jamais jugée ici : elle est signalée à part, dans les doutes de lecture. Les ruptures de construction, la longueur des phrases, le style et les connecteurs relèvent du critère « La syntaxe et le style sont maîtrisés » et ne sont jamais sanctionnés ici.

## La syntaxe et le style sont maîtrisés : phrases correctement construites, propos fluide et cohérent.

- Non maîtrisé : Les phrases sont mal construites ou beaucoup trop longues, le style est confus et, même quand la construction est correcte, on ne comprend pas toujours où l'élève veut en venir. Le propos manque ainsi de cohérence d'une phrase à l'autre.
- Insuffisamment maîtrisé : Des ruptures syntaxiques traversent encore la copie, et le style manque par moments de cohérence, est parfois maladroit ou enfantin.
- En cours de maîtrise : Les phrases sont globalement bien construites, sans ruptures ou presque (on pourra accepter une ou deux ruptures syntaxiques si la copie est par ailleurs bien écrite), et le style est correct, mais il faut encore approfondir l'agencement des connecteurs logiques entre les phrases.
- Maîtrisé : Aucune rupture syntaxique : les phrases, y compris complexes, sont correctement construites et agencées ; le style est fluide et propre, avec des connecteurs logiques bien employés entre les phrases.

*Point de vigilance* : Ce critère juge la construction des phrases (ruptures syntaxiques, phrases trop longues ou inachevées), le style et la cohérence du propos à l'échelle de la phrase et du paragraphe, y compris les connecteurs logiques entre les phrases. La cohérence d'ensemble du devoir et les transitions entre ses parties relèvent du critère de la progression. Les fautes d'orthographe lexicale ou grammaticale ne sont JAMAIS sanctionnées ici : elles relèvent du critère « L'orthographe (lexicale et grammaticale, accents compris) est maîtrisée ».

## Le niveau de langue employé est bien adapté à l'exercice, avec un vocabulaire précis et varié.

- Non maîtrisé : L'élève utilise un vocabulaire trop familier et oral.
- Insuffisamment maîtrisé : L'élève utilise un vocabulaire oscillant encore beaucoup trop entre le niveau de langue attendu et le niveau familier / oral.
- En cours de maîtrise : L'élève utilise un niveau de langue approprié, mais quelques mots de vocabulaire pourraient encore être corrigés, ou bien le vocabulaire, correct, reste pauvre, répétitif ou imprécis.
- Maîtrisé : L'élève utilise un niveau de langue parfaitement adapté à l'exercice, sans oralités ni familiarités, avec un vocabulaire précis et varié.`

// "Contraction et essai" (Gabriel, 2026-12-30) — the 1ère techno épreuve:
// the contraction grid and the essai grid, each demoted one level under an
// "Exercice" header. The language criteria appear in BOTH parts, on purpose
// (language is graded once per exercise). Their texts repeat, so
// parseFilledGrid matches repeated criterion texts in order. subtotals:
// the fiche shows each exercise's points (/10 with the default barème)
// before the /20.
var CONTRACTION_ESSAI_MD = "# Exercice 1 — Contraction de texte\n\n" + demoteHeadings(CONTRACTION_MD) +
  "\n\n# Exercice 2 — Essai\n\n" + demoteHeadings(ESSAI_MD)

// hasPlan: the agent also reads the student's plan off the copy (problématique,
// axes, sous-parties) before judging — shown beside the grid, optionally in
// the PDF (Gabriel, 2026-10-27). Hybrid grids always do.
var GRIDS = [
  { id: "commentaire", name: "Commentaire EAF", hasPlan: true, rows: parseGridMarkdown(COMMENTAIRE_EAF_MD) },
  // Renamed from "Commentaire formatif" (Gabriel, 2026-10-01) — id kept
  // unchanged, stored answers key off id, not name, see the header comment
  // above.
  // Rewritten 2027-01-01 (audit after a 9,5/20 copy Gabriel would have given
  // 6): single ownership per defect, « copie très incomplète » caps,
  // Construction → Progression (same row), new Conclusion row (indices of
  // the language rows shifted by one: barèmes must be re-entered).
  { id: "commentaire-formatif", name: "Commentaire de texte", hasPlan: true, planKind: "commentaire", rows: parseGridMarkdown(COMMENTAIRE_FORMATIF_MD) },
  { id: "dissertation", name: "Dissertation", hasPlan: true, planKind: "dissertation", rows: parseGridMarkdown(DISSERTATION_MD) },
  // correctionsOnly: offered in the Corrections tab, not in Eval. Compétences
  // (nothing to hand over to an agent there).
  { id: "commentaire-hybride", name: "Commentaire de texte (hybride)", hybrid: true, correctionsOnly: true, rows: buildHybridRows() },
  { id: "introduction", name: "Introduction", rows: parseGridMarkdown(INTRODUCTION_MD) },
  { id: "paragraphe-argumente", name: "Paragraphe argumenté", rows: parseGridMarkdown(PARAGRAPHE_ARGUMENTE_MD) },
  { id: "plan-detaille-guide", name: "Plan détaillé guidé", rows: parseGridMarkdown(PLAN_DETAILLE_GUIDE_MD) },
  // bullets: true → Corrections pipeline writes bullet comments instead of
  // an appreciation (see Panel.qml / CommentGuidePromptBuilder.js).
  { id: "commentaire-guide", name: "Commentaire guidé", bullets: true, hasPlan: true,
    // The headings the bullet comments are grouped under (see
    // CommentGuidePromptBuilder.js) — one per criterion, except that the
    // orthography/syntax criterion is split in two (Gabriel, 2026-10-15) so
    // that a per-category cap of 2 leaves room for both.
    categories: ["Compréhension", "Analyse", "Interprétation", "Mise en page", "Construction", "Introduction", "Développement", "Orthographe", "Syntaxe et ponctuation", "Style", "Niveau de langue"],
    rows: parseGridMarkdown(COMMENTAIRE_GUIDE_MD) },
  { id: "plan-introduction-et-paragraphe", name: "Plan, introduction et paragraphe", rows: buildPlanIntroParagrapheRows() },
  { id: "variante-plan-intro-para", name: "Variante Plan Intro. Para.", rows: buildPlanIntroParagrapheRows(buildVariantePlanIntroMd()) },
  { id: "oral-explication", name: "Oral : explication de texte", rows: parseGridMarkdown(ORAL_EXPLICATION_MD) },
  { id: "lecture-analytique", name: "Lecture analytique", rows: parseGridMarkdown(LECTURE_ANALYTIQUE_MD) },
  // planKind "lecture-analytique": the agent lists the procédés (numbered)
  // instead of a plan; planTitle replaces "Plan de la copie" on screen/PDF.
  { id: "lecture-analytique-ecrite", name: "Lecture analytique (écrit)", correctionsOnly: true, hasPlan: true,
    planKind: "lecture-analytique", planTitle: "Relevé des procédés",
    categories: ["Procédés", "Compréhension", "Effet produit", "Citations", "Lisibilité", "Richesse du relevé", "Expression"],
    rows: parseGridMarkdown(LECTURE_ANALYTIQUE_ECRITE_MD) },
  { id: "contraction", name: "Contraction", rows: parseGridMarkdown(CONTRACTION_MD) },
  // planKind "essai": the plan the agent reads off the copy is an essay
  // plan (parts, arguments, references), not a commentary plan.
  { id: "essai", name: "Essai", hasPlan: true, planKind: "essai", webCheck: true, rows: parseGridMarkdown(ESSAI_MD) },
  // webCheck: the agent may use WebSearch to check that cited books exist.
  // exercises: the copy holds two exercises, which the agent locates first
  // (see CompetencyPromptBuilder.buildFillGridPrompt).
  { id: "contraction-et-essai", name: "Contraction et essai", hasPlan: true, planKind: "essai", subtotals: true, webCheck: true,
    exercises: ["la contraction de texte", "l'essai"], rows: parseGridMarkdown(CONTRACTION_ESSAI_MD) }
]

function findGrid(id) {
  for (var i = 0; i < GRIDS.length; i++) if (GRIDS[i].id === id) return GRIDS[i]
  return null
}

// Fraction of a criterion's own points earned at each palier — Gabriel,
// 2026-09-27, replacing the earlier weighted-AVERAGE-of-official-barème-
// midpoints model: that one had a hard mathematical floor (an average can
// never go below its worst input, so a copy weak on EVERY criterion still
// landed around 9/20, the "Insuffisamment maîtrisé" midpoint, no matter
// how weights were redistributed — verified on a real copy). A SUM of
// earned points has no such floor: a copy weak across the board can
// genuinely sum to a low total, because weaknesses accumulate instead of
// averaging out.
var PALIER_FRACTIONS = [0, 1 / 3, 2 / 3, 1] // Non maîtrisé, Insuffisant, En cours, Maîtrisé

// weights: { "<rowIndex>": points out of 20 } — Gabriel assigns each
// criterion its own point value (ideally summing to 20 across the grid,
// not enforced here), via the "⚖️ Répartir les points" popover. Each
// checked, weighted row contributes points × PALIER_FRACTIONS[level] to
// the total; unweighted or not-yet-checked rows contribute nothing rather
// than being counted as 0, so a partially-filled grid still gives a
// sensible running total. Deliberately produces ONE exact number (Gabriel:
// "chiffrer exactement sur 20 points") rather than a range — severe and
// bienveillante both carry it, so the rest of the pipeline (override,
// display, export) doesn't need to change shape. Gabriel then reweights
// this by hand as needed (progrès de l'élève, contexte du devoir...) —
// this is a starting figure, not a verdict.
// Note scales offered in "Barème" (Gabriel, 2026-10-07: 5/10/15/20, was
// 10/20 only). Anything else falls back to 20.
var BAREME_TOTALS = [5, 10, 15, 20]

function normalizeBaremeTotal(t) {
  var n = Number(t)
  return BAREME_TOTALS.indexOf(n) !== -1 ? n : 20
}

// Converts a per-criterion points map { [rowIndex]: points } from one
// barème to another (Gabriel, 2026-10-07), so switching /20 → /10 keeps
// each criterion's share instead of leaving points that no longer fit the
// scale. Half-point steps like the rest of the barème; the rounding
// leftovers are handed out by largest remainder so the new total is exact
// (ex. 4 × 5 pts /20 → /15 gives 4 + 4 + 3,5 + 3,5, not 4 × 4 = 16).
function scaleWeights(weights, fromTotal, toTotal) {
  weights = weights || {}
  var keys = Object.keys(weights)
  if (!keys.length || !(fromTotal > 0) || fromTotal === toTotal) return weights
  var factor = toTotal / fromTotal
  var sum = 0
  keys.forEach(function(k) { sum += Number(weights[k]) || 0 })
  var target = Math.round(sum * factor * 2) / 2
  var items = keys.map(function(k) {
    var exact = (Number(weights[k]) || 0) * factor
    var floored = Math.floor(exact * 2) / 2
    return { key: k, value: floored, rest: exact - floored }
  })
  var given = 0
  items.forEach(function(it) { given += it.value })
  items.slice().sort(function(a, b) { return b.rest - a.rest }).forEach(function(it) {
    if (given + 0.25 < target) { it.value += 0.5; given += 0.5 }
  })
  var out = {}
  items.forEach(function(it) { if (it.value > 0) out[it.key] = it.value })
  return out
}

function computeWeightedNote(grid, checks, weights) {
  if (!grid) return { severe: "", bienveillante: "" }
  checks = checks || {}
  weights = weights || {}
  var total = 0
  var anyAssigned = false
  grid.rows.forEach(function(row, idx) {
    if (!row.checkable) return
    var points = Number(weights[idx] || 0)
    if (points <= 0) return
    var level = checks[idx]
    if (level === undefined || level === null || PALIER_FRACTIONS[level] === undefined) return
    anyAssigned = true
    total += points * PALIER_FRACTIONS[level]
  })
  if (!anyAssigned) return { severe: "", bienveillante: "" }
  var note = formatNote(total)
  return { severe: note, bienveillante: note }
}

// Points earned per top-level section (Gabriel, 2026-12-30, "Contraction
// et essai": show each exercise's /10 before the /20). Same arithmetic as
// computeWeightedNote; max = the section's weighted points. A section with
// no weighted row is left out. Label: what follows "— " in the header.
function computeSectionSubtotals(grid, checks, weights) {
  if (!grid || !grid.subtotals) return []
  checks = checks || {}
  weights = weights || {}
  var out = []
  var cur = null
  grid.rows.forEach(function(row, idx) {
    if (!row.checkable && row.level === 1) {
      var t = String(row.text)
      var dash = t.indexOf("— ")
      cur = { label: dash !== -1 ? t.slice(dash + 2).trim() : t, earned: 0, max: 0, assigned: false }
      out.push(cur)
      return
    }
    if (!row.checkable || !cur) return
    var points = Number(weights[idx] || 0)
    if (points <= 0) return
    cur.max += points
    var level = checks[idx]
    if (level === undefined || level === null || PALIER_FRACTIONS[level] === undefined) return
    cur.assigned = true
    cur.earned += points * PALIER_FRACTIONS[level]
  })
  return out.filter(function(s) { return s.max > 0 })
}

// "Contraction de texte : 7,5/10 · Essai : 6/10" — "" when the grid has no
// subtotals or nothing is ticked yet.
function formatSectionSubtotals(grid, checks, weights) {
  var subs = computeSectionSubtotals(grid, checks, weights)
  if (!subs.length || !subs.some(function(s) { return s.assigned })) return ""
  return subs.map(function(s) { return s.label + " : " + (s.assigned ? formatNote(s.earned) : "—") + "/" + formatNote(s.max) }).join(" · ")
}

// "1/3 temps" adjustment, same rule as the Corrections tab's questionnaire
// (QuestionnaireGrid.tiersTempsNote, Gabriel 2026-10-13): the student gets
// back a fraction K of the points lost —
//   final = note + K × (barème − note), rounded to the half point, capped
// at the barème. `note` is the formatted string ("13,5"); returns the same
// kind of string, or the input unchanged if it is not a number.
var TIERS_TEMPS_K = 0.15

function applyTiersTemps(note, total) {
  var n = Number(String(note === undefined || note === null ? "" : note).trim().replace(",", "."))
  if (String(note || "").trim() === "" || !isFinite(n)) return note
  var t = Number(total) > 0 ? Number(total) : 20
  return formatNote(Math.min(t, n + TIERS_TEMPS_K * (t - n)))
}

// French grading convention: halves only ("14" or "14,5", never "14,4"),
// comma as the decimal separator — Gabriel, 2026-09-27 (arbitrary tenths
// with a period read as a formatting bug, not a real grade).
function formatNote(n) {
  var rounded = Math.round(n * 2) / 2
  if (Math.abs(rounded - Math.round(rounded)) < 0.01) return String(Math.round(rounded))
  return String(Math.floor(rounded)) + ",5"
}

// Typst's reserved markup characters — escaped so a criterion/name/class
// containing one of these renders as literal text instead of breaking out
// into markup (e.g. a class name with a "#" in it).
function escapeTypst(s) {
  return String(s || "").replace(/[\\#*_$<>@`]/g, "\\$&")
}

// A hard line break the user typed (Enter) must survive into the PDF as a
// visual line break, not get folded into a space the way a lone newline
// normally is in Typst markup — hence #linebreak() between escaped lines
// rather than just joining on "\n".
function toTypstMultiline(text) {
  return escapeTypst(text).split("\n").join(" #linebreak() ")
}

// French school year (rentrée in September) for the footer — "2026-2027"
// from a date anywhere between September 2026 and August 2027 inclusive.
function currentSchoolYear() {
  var now = new Date()
  var y = now.getFullYear()
  return (now.getMonth() + 1 >= 9) ? (y + "-" + (y + 1)) : ((y - 1) + "-" + y)
}

// payload: { checks: { [rowIndex]: colIndex }, appreciation, note,
// justifications, includeJustifications, inlineNote } for one student on
// one grid. justifications/includeJustifications/inlineNote are all
// optional (Gabriel, 2026-09-27, for the Corrections tab's grid-first
// pipeline only — the older Eval. Compétences tab never sets them, and
// omitting them here reproduces exactly its previous output, unchanged).
// intitule is the assignment's own title (e.g. "Devoir sur table n°2"),
// shown as a header — omitted entirely if blank. baremeTotal (Gabriel,
// 2026-10-01) is the évaluation's own grading scale (10 or 20) — only the
// Corrections tab's évaluations carry one (CorrectionsStore.Evaluation
// .baremeTotal); the older Eval. Compétences tab's own call site omits it,
// defaulting to 20, unchanged. Produces a self-contained .typ source (no
// external imports/template) so it compiles standalone via `typst compile`.
function buildTypstSource(studentLabel, className, grid, payload, intitule, baremeTotal) {
  var footerText = "M.Harfield - " + escapeTypst(className) + " - " + currentSchoolYear()
  var lines = []
  lines.push("#set page(")
  lines.push("  margin: 2cm,")
  lines.push("  footer: align(center)[_" + footerText + "_]")
  lines.push(")")
  // hyphenate: true matters here — "Insuffisamment" alone is wider than the
  // narrow 2.1cm level columns below, and without it Typst won't break a
  // long word without a space, so it just overflows into the next column.
  lines.push("#set text(size: 11pt, lang: \"fr\", hyphenate: true)")
  lines.push("")
  lines.push(buildTypstBody(studentLabel, grid, payload, intitule, baremeTotal))
  return lines.join("\n")
}

// One student's grid/appréciation/note content, no page setup — factored out
// of buildTypstSource (Gabriel, 2026-10-08) so buildClassEvaluationTypst
// below can repeat it once per student inside a SINGLE document (one
// #set page, shared footer) instead of duplicating the whole page-setup
// preamble per student.
function buildTypstBody(studentLabel, grid, payload, intitule, baremeTotal) {
  payload = payload || {}
  var total = normalizeBaremeTotal(baremeTotal)
  var checks = payload.checks || {}
  var justifications = payload.justifications || {}
  var appreciation = String(payload.appreciation || "").trim()
  var note = String(payload.note || "").trim()
  // noteBase (Eval. Compétences only): the note BEFORE the "1/3 temps"
  // adjustment, set when that adjustment is applied — both are shown.
  var noteBase = String(payload.noteBase || "").trim()
  var noteFull = !note ? "" : (noteBase && noteBase !== note
    ? escapeTypst(noteBase) + "/" + total + " → " + escapeTypst(note) + "/" + total + " (1/3 temps)"
    : escapeTypst(note) + "/" + total)
  intitule = String(intitule || "").trim()
  var lines = []
  if (intitule) {
    lines.push("#align(center)[#text(size: 13pt, weight: \"bold\")[" + escapeTypst(intitule) + "]]")
    lines.push("#v(0.8em)")
  }
  lines.push("#text(size: 16pt, weight: \"bold\")[" + escapeTypst(studentLabel) + "]")
  lines.push("#v(0.4em)")
  lines.push("#text(size: 13pt, weight: \"bold\")[" + escapeTypst(grid.name) + "]")
  lines.push("#v(0.6em)")
  lines.push("")
  // Fixed, narrow level columns (Critères takes whatever's left) so the
  // table doesn't balloon out with "auto" — headers wrap onto two lines
  // where needed, same trade-off as the app's own table.
  lines.push("#table(")
  lines.push("  columns: (1fr, 2.1cm, 2.1cm, 2.1cm, 2.1cm),")
  lines.push("  align: (left, center, center, center, center),")
  lines.push("  table.header([*Critères*], " + COLUMNS.map(function(c) { return "[*" + escapeTypst(c) + "*]" }).join(", ") + "),")
  grid.rows.forEach(function(row, idx) {
    if (!row.checkable) {
      lines.push("  table.cell(colspan: 5, fill: luma(235))[" + (row.italic ? "_*" + escapeTypst(row.text) + "*_" : "*" + escapeTypst(row.text) + "*") + "],")
      return
    }
    var marks = [0, 1, 2, 3].map(function(ci) { return checks[idx] === ci ? "X" : "" })
    if (row.level > 1) {
      // A sub-item under a greyed section header: indented (#h) and
      // lightly shaded across the whole row, so it visually reads as
      // belonging to that header rather than a top-level criterion.
      var label = "table.cell(fill: luma(248))[#h(1em)" + (row.italic ? "_" + escapeTypst(row.text) + "_" : escapeTypst(row.text)) + "]"
      var cells = marks.map(function(m) { return "table.cell(fill: luma(248))[" + m + "]" })
      lines.push("  " + label + ", " + cells.join(", ") + ",")
    } else {
      var plainCells = marks.map(function(m) { return "[" + m + "]" })
      lines.push("  [" + (row.italic ? "_" + escapeTypst(row.text) + "_" : escapeTypst(row.text)) + "], " + plainCells.join(", ") + ",")
    }
  })
  lines.push(")")
  lines.push("")
  // Hybrid grid, "plan dans le PDF" ticked: the plan the agent extracted
  // from the copy, one line each (toTypstMultiline keeps the line breaks).
  var planText = String(payload.plan || "").trim()
  if (planText) {
    lines.push("#v(0.8em)")
    lines.push("*" + escapeTypst(grid.planTitle || "Plan de la copie") + "*")
    lines.push("")
    lines.push(toTypstMultiline(planText))
    lines.push("")
  }
  if (payload.includeJustifications) {
    lines.push("#v(0.8em)")
    lines.push("*Commentaires par critère*")
    lines.push("")
    grid.rows.forEach(function(row, idx) {
      if (!row.checkable) return
      var j = String(justifications[idx] || "").trim()
      if (!j) return
      lines.push("- *" + escapeTypst(row.text) + "* — " + escapeTypst(j))
    })
    lines.push("")
  }
  lines.push("#v(1.2em)")
  // Commentaire guidé (Gabriel, 2026-10-19): the appréciation (summary of
  // the per-critère comments) and the bullet "Commentaires" are two separate
  // sections, each left out of the PDF when empty (Panel.qml blanks the
  // section whose "Afficher dans le PDF" box is unticked).
  //
  // Same layout for every grid, in both tabs (Gabriel, 2026-10-27): the
  // appréciation is written by hand only and its section appears only when
  // something is written; the comments are the "Exercice de correction".
  if (appreciation) {
    lines.push("*Appréciation*")
    lines.push("")
    lines.push(toTypstMultiline(appreciation))
    lines.push("")
  }
  if ((payload.comments || []).length) {
    if (appreciation) lines.push("#v(0.6em)")
    lines.push("*Exercice de correction*")
    lines.push("")
    lines.push("_Relisez votre copie et cochez chaque point une fois corrigé._")
    lines.push("")
    // Checkbox list (Gabriel, 2026-10-19): one ☐ per task, wrapped lines
    // hang under the text rather than under the box.
    ;(payload.comments || []).forEach(function(c) {
      lines.push("#grid(columns: (1.4em, 1fr), column-gutter: 0em, row-gutter: 0.5em)[☐][" + escapeTypst(c.text) + "]")
      lines.push("#v(0.3em)")
    })
    lines.push("")
  }
  var subtotals = String(payload.subtotals || "").trim()
  if (subtotals) {
    lines.push("#v(0.6em)")
    lines.push("*" + escapeTypst(subtotals) + "*")
  }
  if (payload.inlineNote || payload.bulletsMode) {
    // Grid-first pipeline (Corrections tab): the note sits on its own bold
    // line (Gabriel, 2026-09-27 / 2026-10-15).
    if (note) {
      lines.push("#v(0.6em)")
      lines.push("*" + noteFull + "*")
    }
  } else {
    // Eval. Compétences tab: classic "Note : …… / 20" line, left blank for
    // a hand-written note when none is set.
    lines.push("#v(1em)")
    lines.push("*Note : * " + (note ? (noteBase && noteBase !== note ? noteFull : escapeTypst(note) + " / " + total) : "…… / " + total))
  }
  return lines.join("\n")
}

// "📑 Exporter toutes les fiches corrigées (.pdf)" (Gabriel, 2026-10-08) —
// one combined PDF for the whole class's current évaluation, one grid per
// page. `entries`: [{ studentLabel, payload }], already filtered by the
// caller to "corrigé" students/binômes only (Panel.qml's
// evaluationStudentDone()) and already deduped to one entry per binôme
// (Panel.qml's evaluationStudentListOptions() dedup) — this function just
// lays each one out, it doesn't decide who's in or out. A single #set
// page/text preamble, each student's buildTypstBody() separated by
// #pagebreak() so the shared footer repeats on every page without
// duplicating the preamble per student.
function buildClassEvaluationTypst(className, grid, intitule, baremeTotal, entries) {
  var footerText = "M.Harfield - " + escapeTypst(className) + " - " + currentSchoolYear()
  var lines = []
  lines.push("#set page(")
  lines.push("  margin: 2cm,")
  lines.push("  footer: align(center)[_" + footerText + "_]")
  lines.push(")")
  lines.push("#set text(size: 11pt, lang: \"fr\", hyphenate: true)")
  lines.push("")
  lines.push((entries || []).map(function(e) {
    return buildTypstBody(e.studentLabel, grid, e.payload, intitule, baremeTotal)
  }).join("\n\n#pagebreak()\n\n"))
  return lines.join("\n")
}

// A pipe inside a GFM table cell breaks the table; a literal newline would
// too (it'd be read as a new table row), so both get neutralized — no
// other escaping needed for plain markdown the way Typst needs escapeTypst.
function escapeMarkdownCell(s) {
  return String(s || "").replace(/\|/g, "\\|").replace(/\r?\n/g, " ")
}

// Plain-markdown twin of buildTypstSource (Gabriel, 2026-10-01, "Eval.
// Compétences" tab's own "📋 Copier le code markdown" button) — same
// payload shape, no justifications/inlineNote support since that tab never
// sets them (grid-first Corrections pipeline only, see buildTypstSource's
// own header comment). A plain GFM table can't colspan, so a non-checkable
// section-header row just gets its text bolded in the first column with
// the level columns left blank, rather than Typst's shaded colspan cell.
function buildMarkdownSource(studentLabel, className, grid, payload, intitule, baremeTotal) {
  payload = payload || {}
  var checks = payload.checks || {}
  var appreciation = String(payload.appreciation || "").trim()
  var note = String(payload.note || "").trim()
  var noteBase = String(payload.noteBase || "").trim()
  intitule = String(intitule || "").trim()
  var total = normalizeBaremeTotal(baremeTotal)
  var lines = []
  if (intitule) {
    lines.push("## " + intitule)
    lines.push("")
  }
  lines.push("**" + studentLabel + "** — " + grid.name + " (" + className + ")")
  lines.push("")
  lines.push("| Critères | " + COLUMNS.join(" | ") + " |")
  lines.push("| --- | " + COLUMNS.map(function() { return ":-:" }).join(" | ") + " |")
  grid.rows.forEach(function(row, idx) {
    if (!row.checkable) {
      lines.push("| " + (row.italic ? "***" + escapeMarkdownCell(row.text) + "***" : "**" + escapeMarkdownCell(row.text) + "**") + " | " + COLUMNS.map(function() { return " " }).join(" | ") + " |")
      return
    }
    var marks = [0, 1, 2, 3].map(function(ci) { return checks[idx] === ci ? "X" : " " })
    var label = (row.level > 1 ? "&nbsp;&nbsp;" : "") + (row.italic ? "*" + escapeMarkdownCell(row.text) + "*" : escapeMarkdownCell(row.text))
    lines.push("| " + label + " | " + marks.join(" | ") + " |")
  })
  lines.push("")
  // Same layout as buildTypstBody(): "Appréciation" only when written by
  // hand, comments as an "Exercice de correction" checklist.
  if (appreciation) {
    lines.push("**Appréciation**")
    lines.push("")
    lines.push(appreciation)
    lines.push("")
  }
  if ((payload.comments || []).length) {
    lines.push("**Exercice de correction**")
    lines.push("")
    ;(payload.comments || []).forEach(function(c) { lines.push("- [ ] " + escapeMarkdownCell(c.text)) })
    lines.push("")
  }
  if (String(payload.subtotals || "").trim()) {
    lines.push("**" + String(payload.subtotals).trim() + "**")
    lines.push("")
  }
  lines.push("**Note : " + (note && noteBase && noteBase !== note
    ? noteBase + " / " + total + " → " + note + " / " + total + " (1/3 temps)"
    : (note || "……") + " / " + total) + "**")
  return lines.join("\n")
}
