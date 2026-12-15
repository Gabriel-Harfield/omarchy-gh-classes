// « Remarques » de l'enseignant (dictées ou tapées) confrontées à la grille
// déjà remplie par l'agent — onglet Correction Auto (Gabriel, 2026-12-15).
// Facultatif, et toujours APRÈS la correction : les deux lectures de la
// copie doivent rester indépendantes. L'agent ne réécrit rien lui-même : il
// PROPOSE, critère par critère, et Gabriel accepte ou garde.
//
// Trois sortes de propositions (voir CorrectionsStore.sanitizeConfrontation) :
//   "change"     — les remarques conduisent à un autre palier ;
//   "complement" — même palier, mais la justification gagne à être complétée ;
//   "conflict"   — un FAIT vérifiable de la copie contredit la remarque.

.pragma library

var COLUMNS = ["Non maîtrisé", "Insuffisamment maîtrisé", "En cours de maîtrise", "Maîtrisé"]

// params: { gridName, rows, gridRubricText, checks, justifications, remarks,
//           copyPath, sujetPath, corrigePath, writingMode, niveauClasse,
//           complements, guided, tiersTemps }
function buildPrompt(params) {
  var p = params || {}
  var rows = p.rows || []
  var checks = p.checks || {}
  var justifications = p.justifications || {}
  var lines = []
  lines.push("Tu es un agent de correction pédagogique, invoqué automatiquement. Une grille par compétences a déjà été remplie par un premier correcteur (un agent) qui a lu la copie d'un élève. L'enseignant a lu la même copie de son côté et a noté ses propres remarques. Ta tâche : CONFRONTER les deux et proposer les modifications de la grille qui en découlent. L'enseignant validera ou refusera chacune d'elles.")
  lines.push("")
  lines.push("## Remarques de l'enseignant")
  lines.push("Elles ont pu être dictées au fil de la lecture : attends-toi à des fragments, des reprises et des erreurs de transcription automatique (mots mal reconnus, homophones). Rétablis le mot évident ; si le sens d'une remarque reste incertain, ne devine pas : signale-la comme ambiguë (voir le format).")
  lines.push("<remarques>")
  lines.push(String(p.remarks || "").trim())
  lines.push("</remarques>")
  lines.push("")
  lines.push("## Grille déjà remplie — « " + String(p.gridName || "") + " »")
  rows.forEach(function(row, idx) {
    if (!row.checkable) { lines.push("# " + row.text); return }
    var level = checks[idx]
    lines.push("- [" + idx + "] " + row.text)
    lines.push("  Palier actuel : " + ((level !== undefined && COLUMNS[level]) ? COLUMNS[level] : "(non rempli)"))
    if (justifications[idx]) lines.push("  Justification actuelle : " + justifications[idx])
  })
  lines.push("")
  if (String(p.gridRubricText || "") !== "") {
    lines.push("## Description officielle des paliers")
    lines.push(String(p.gridRubricText))
    lines.push("")
  }
  if (p.niveauClasse || p.complements || p.guided) {
    lines.push("## Contexte")
    if (p.niveauClasse) lines.push("Niveau de classe : " + String(p.niveauClasse) + ".")
    if (p.complements) lines.push("Complément propre à cette évaluation : " + String(p.complements))
    if (p.guided) lines.push("Exercice guidé : le sujet donne à l'élève tout ou partie de la problématique et du plan ; respecte les points de vigilance de la grille à ce sujet." + (p.tiersTemps ? " Cet élève a un 1/3 temps : la sous-partie II-b n'est pas exigée." : ""))
    lines.push("")
  }
  lines.push("## Fichiers")
  lines.push("- Copie de l'élève (PDF, " + (p.writingMode === "tapuscrit" ? "tapuscrite" : "manuscrite") + ", anonymisée) : " + String(p.copyPath || ""))
  if (p.sujetPath) lines.push("- Sujet (PDF, à ouvrir seulement si une remarque l'exige) : " + String(p.sujetPath))
  if (p.corrigePath) lines.push("- Corrigé (PDF, à ouvrir seulement si une remarque l'exige) : " + String(p.corrigePath))
  lines.push("Lis la copie pour vérifier ce que disent les remarques.")
  lines.push("")
  lines.push("## Règles")
  lines.push("- Ne réexamine QUE les critères dont les remarques parlent. Le silence de l'enseignant sur un critère ne veut rien dire : n'en parle pas. Ne refais pas la correction.")
  lines.push("- Une remarque peut toucher plusieurs critères, mais ne sanctionne pas deux fois le même défaut sans raison : rattache-la d'abord au critère qui la concerne le plus directement.")
  lines.push("- Le JUGEMENT appartient à l'enseignant (sévérité, qualité d'une analyse, pertinence d'une interprétation, importance d'un défaut) : s'il juge autrement que la grille, propose le palier qui correspond à son jugement, sans le contester. S'il nomme lui-même un palier, c'est ce palier.")
  lines.push("- Les FAITS se vérifient dans la copie (une citation présente ou absente, une partie manquante, un mot réellement écrit). Si la copie contredit nettement un fait affirmé par l'enseignant, dis-le : c'est un DÉSACCORD, avec le numéro de page et la citation exacte. Ne te range pas à son avis par politesse. Mais si tu n'es pas sûr de ta lecture, il n'y a pas de désaccord.")
  lines.push("- Si la grille disait déjà la même chose que la remarque, sur le même palier, n'écris rien pour ce critère.")
  lines.push("")
  lines.push("## Format de réponse strict — réponds UNIQUEMENT avec ce format, rien avant ni après")
  lines.push("Un bloc par critère à modifier ou en désaccord, séparés par une ligne vide :")
  lines.push("")
  lines.push("CRITERE: [<numéro>] <texte du critère>")
  lines.push("VERDICT: <changement|complément|désaccord>")
  lines.push("PALIER: <" + COLUMNS.join("|") + ">")
  lines.push("JUSTIFICATION: <1 à 3 phrases>")
  lines.push("OBJECTION: <seulement pour un désaccord : une phrase, avec la page et la citation exacte de la copie>")
  lines.push("")
  lines.push("- « changement » : la remarque conduit à un autre palier que le palier actuel.")
  lines.push("- « complément » : le palier reste le même, mais la remarque apporte un élément important absent de la justification actuelle.")
  lines.push("- « désaccord » : un fait de la copie contredit la remarque. PALIER et JUSTIFICATION sont alors ceux qui s'appliqueront si l'enseignant maintient sa remarque.")
  lines.push("- JUSTIFICATION remplacera entièrement la justification actuelle : reprends-en ce qui reste vrai, retire ce que la remarque corrige, ajoute ce qu'elle apporte et rien d'autre. Style sobre et factuel, à l'impersonnel ou à la troisième personne : ni tutoiement ni vouvoiement, ni compliment, ni encouragement, ni conseil. Ne mentionne ni l'enseignant, ni ses remarques, ni le premier correcteur.")
  lines.push("")
  lines.push("S'il n'y a aucun critère à modifier, écris seulement : AUCUN CHANGEMENT")
  lines.push("")
  lines.push("Termine par les remarques que tu n'as pas pu exploiter, s'il y en a (sinon, omets cette section) :")
  lines.push("")
  lines.push("## Remarques non rattachées")
  lines.push("- [ambiguë] <la remarque, et ce qui est incertain en quelques mots>")
  lines.push("- [hors grille] <la remarque qui ne correspond à aucun critère>")
  lines.push("")
  lines.push("## Consignes techniques")
  lines.push("- Ne lis aucun autre fichier que ceux listés ci-dessus, n'en écris aucun, et ne cherche pas à identifier l'élève.")
  lines.push("- Ne pose aucune question : personne ne peut te répondre dans l'immédiat.")
  return lines.join("\n")
}

function _field(block, name) {
  var m = block.match(new RegExp("(?:^|\\n)\\s*" + name + "\\s*:\\s*([\\s\\S]*?)(?=\\n\\s*(?:CRITERE|VERDICT|PALIER|JUSTIFICATION|OBJECTION)\\s*:|\\n##|$)", "i"))
  return m ? m[1].trim() : ""
}

// → { ok, proposals: { "<rowIndex>": { kind, col, justification, objection } },
//     unmatched: [text] }. ok = false quand la réponse ne suit pas du tout le
// format (à traiter comme un échec, jamais comme « aucun changement »).
// `checks` = la grille telle qu'elle a été envoyée : le genre annoncé par
// l'agent est recalé sur le palier réel (un « changement » vers le palier
// déjà coché est un complément, et inversement).
function parse(text, rows, checks) {
  var t = String(text || "").replace(/\r/g, "").replace(/\*\*/g, "")
  var proposals = {}
  var unmatched = []
  var tail = t.match(/##\s*Remarques non rattach[ée]es\s*\n([\s\S]*)$/i)
  if (tail) {
    tail[1].split("\n").forEach(function(l) {
      var m = l.match(/^\s*[-*]\s+(.*\S)\s*$/)
      if (m && !/^(ras|aucune?)\.?$/i.test(m[1])) unmatched.push(m[1])
    })
  }
  var body = tail ? t.slice(0, tail.index) : t
  var columnNames = COLUMNS.map(function(c) { return c.toLowerCase() })
  body.split(/\n(?=\s*CRITERE\s*:)/i).forEach(function(b) {
    var idxM = _field(b, "CRITERE").match(/^\[?\s*(\d+)\s*\]?/)
    if (!idxM) return
    var idx = parseInt(idxM[1], 10)
    var row = (rows || [])[idx]
    if (!row || !row.checkable) return
    var col = columnNames.indexOf(_field(b, "PALIER").replace(/[.\s]+$/, "").toLowerCase())
    if (col === -1) return
    var justification = _field(b, "JUSTIFICATION")
    var objection = _field(b, "OBJECTION")
    var same = (checks || {})[idx] === col
    var kind
    if (/^d[ée]saccord/i.test(_field(b, "VERDICT")) && objection !== "") kind = "conflict"
    else if (!same) kind = "change"
    else if (justification !== "") kind = "complement"
    else return
    proposals[String(idx)] = { kind: kind, col: col, justification: justification, objection: kind === "conflict" ? objection : "" }
  })
  var ok = Object.keys(proposals).length > 0 || unmatched.length > 0 || /AUCUN CHANGEMENT/i.test(t)
  return { ok: ok, proposals: proposals, unmatched: unmatched }
}
