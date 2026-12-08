// "Mode dictée" (Gabriel, 2026-12-06) for the Eval. Compétences tab.
//
// Gabriel reads a copy in one go and comments it aloud (Voxtype → text),
// or types his remarks when dictating isn't possible (X13, shared
// workroom). ONE headless call then turns that whole transcript into:
// a level per criterion, an appréciation, and exercices de remédiation —
// all of them proposals he validates in the tab, never final as-is.
//
// The agent has NOT read the copy: the transcript is its only source.
// That is the whole point of this prompt — the tab's earlier appreciation
// generator was removed (2026-10-08) because it kept writing as though it
// had read the copy; here every claim must come from what the teacher
// said.

.pragma library

var COLUMN_NAMES = ["Non maîtrisé", "Insuffisamment maîtrisé", "En cours de maîtrise", "Maîtrisé"]

// params: { gridName, rows, rubricText, checks (teacher's current ticks,
// { [rowIndex]: colIndex }), transcript, intitule }
function buildDicteePrompt(params) {
  var p = params || {}
  var rows = p.rows || []
  var checks = p.checks || {}
  var L = []
  L.push("Tu es l'assistant d'un professeur de lettres de lycée. Le professeur vient de lire une copie d'élève en la commentant à voix haute ; ses remarques ont été transcrites automatiquement (reconnaissance vocale) ou tapées à la main. Tu n'as PAS lu la copie : la transcription ci-dessous est ta SEULE source.")
  L.push("")
  L.push("Règles impératives :")
  L.push("- N'invente rien sur la copie. Chaque niveau, chaque phrase de l'appréciation et chaque exercice doit découler d'une remarque du professeur. Ne prétends jamais avoir lu la copie ; n'en cite rien que le professeur n'ait lui-même cité.")
  L.push("- La transcription vient d'une reconnaissance vocale : elle peut contenir des mots mal reconnus (homophones, termes techniques déformés, ponctuation absente), des hésitations, des reprises et des remarques que le professeur se fait à lui-même. Interprète-la avec bon sens, sans en tirer d'information qu'elle ne contient pas.")
  L.push("- Si le professeur indique explicitement un niveau pour un critère, retiens-le.")
  L.push("- Si aucune remarque ne permet de juger un critère, réponds « Non évalué » pour ce critère plutôt que de deviner.")
  L.push("- Ne mentionne jamais le nom d'un élève.")
  L.push("")
  L.push("Grille « " + (p.gridName || "") + " »" + (p.intitule ? " — évaluation : « " + p.intitule + " »" : "") + ". Critères (texte exact à reprendre) :")
  rows.forEach(function(row, idx) {
    if (!row.checkable) { L.push("[" + row.text + "]"); return }
    var c = checks[idx]
    var ticked = (c === undefined || c === null) ? "" : "  (niveau déjà coché à la main par le professeur : " + COLUMN_NAMES[c] + ")"
    L.push("- " + row.text + ticked)
  })
  L.push("")
  L.push("Niveaux possibles : " + COLUMN_NAMES.join(", ") + ". Un niveau coché à la main est une information, pas une consigne : donne ta propre lecture de la transcription ; le professeur comparera.")
  if (p.rubricText) {
    L.push("")
    L.push("Descripteurs des niveaux, par critère :")
    L.push(p.rubricText)
  }
  L.push("")
  L.push("Appréciation (rédigée pour l'élève) :")
  L.push("- Réaliste et honnête sur le niveau réel, mais jamais décourageante : même un point faible se formule de façon constructive.")
  L.push("- Vouvoiement obligatoire (« vous »), jamais de tutoiement.")
  L.push("- Trois temps, dans cet ordre précis et sans exception : 1) méthode ; 2) contenu ; 3) expression écrite. Ne commence jamais par le contenu ou l'expression. Si la transcription ne dit rien d'un des trois temps, passe-le plutôt que d'inventer.")
  L.push("- Un texte fluide de quelques phrases, sans liste à puces, sans titres, appuyé sur les remarques concrètes du professeur (reformulées, pas recopiées).")
  L.push("")
  L.push("Exercices de remédiation (pour l'élève) :")
  L.push("- Deux ou trois exercices courts, ciblés sur les faiblesses principales relevées par le professeur, du plus important au moins important.")
  L.push("- Chaque exercice : un titre court qui nomme la compétence travaillée, puis une consigne concrète, faisable en autonomie en 10 à 20 minutes, au vouvoiement. Appuie-le si possible sur un passage ou un exemple que le professeur a lui-même cité.")
  L.push("- Pas de corrigé. Texte brut, exercices numérotés « 1. », « 2. »…, sans markdown.")
  L.push("- Si la transcription ne relève aucune faiblesse, propose un seul exercice d'approfondissement.")
  L.push("")
  L.push("Format de réponse OBLIGATOIRE, rien avant ni après :")
  L.push("## Appréciation")
  L.push("<texte>")
  L.push("## Exercices de remédiation")
  L.push("<texte>")
  L.push("## Grille")
  L.push("Puis, pour CHAQUE critère de la liste ci-dessus (dans l'ordre, texte exact) :")
  L.push("CRITERE: <texte exact du critère>")
  L.push("PALIER: <un des quatre niveaux, ou Non évalué>")
  L.push("JUSTIFICATION: <une phrase : la remarque du professeur sur laquelle tu t'appuies>")
  L.push("")
  L.push("Transcription des remarques du professeur :")
  L.push("<<<")
  L.push(String(p.transcript || "").trim())
  L.push(">>>")
  return L.join("\n")
}

// → { appreciation, remediation, checks: { [rowIndex]: colIndex },
//     justifications: { [rowIndex]: text } } — rowIndex in the full rows
// array, like the rest of CompetencyGrids. Tolerant: an unparseable or
// "Non évalué" criterion is simply left out.
function parseDicteeOutput(text, rows) {
  var t = String(text || "").replace(/\r/g, "")
  function section(title) {
    var re = new RegExp("##\\s*" + title + "\\s*\\n([\\s\\S]*?)(?=\\n##\\s|\\nCRITERE:|$)", "i")
    var m = t.match(re)
    return m ? m[1].trim() : ""
  }
  var appreciation = section("Appr[ée]ciation")
  var remediation = section("Exercices de rem[ée]diation")

  var byText = {}
  t.split(/\n(?=CRITERE:)/).forEach(function(b) {
    var critM = b.match(/CRITERE:\s*(.+)/)
    var palM = b.match(/PALIER:\s*(.+)/)
    var justM = b.match(/JUSTIFICATION:\s*([\s\S]*?)\s*$/)
    if (!critM || !palM) return
    byText[normalize(critM[1])] = { palier: palM[1].trim(), justification: justM ? justM[1].trim() : "" }
  })

  var lower = COLUMN_NAMES.map(function(c) { return c.toLowerCase() })
  var checks = {}
  var justifications = {}
  ;(rows || []).forEach(function(row, idx) {
    if (!row.checkable) return
    var e = byText[normalize(row.text)]
    if (!e) return
    var col = lower.indexOf(e.palier.replace(/[.*_]/g, "").trim().toLowerCase())
    if (col === -1) return
    checks[idx] = col
    if (e.justification) justifications[idx] = e.justification
  })
  return { appreciation: appreciation, remediation: remediation, checks: checks, justifications: justifications }
}

// Criterion texts are long sentences: tolerate typographic drift (quotes,
// apostrophes, spacing, trailing period) when matching them back.
function normalize(s) {
  return String(s || "").toLowerCase()
    .replace(/[’‘`]/g, "'").replace(/[«»“”"]/g, "")
    .replace(/\s+/g, " ").replace(/[\s.]+$/, "").trim()
}
