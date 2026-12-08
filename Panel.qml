import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "lib/Store.js" as Store
import "lib/RosterParser.js" as RosterParser
import "lib/Draw.js" as Draw
import "lib/Groups.js" as Groups
import "lib/PromptBuilder.js" as PromptBuilder
import "lib/ClaudeRunner.js" as ClaudeRunner
import "lib/Files.js" as Files
import "lib/CorrectionsStore.js" as CorrectionsStore
import "lib/CopyMatcher.js" as CopyMatcher
import "lib/CorrectionPromptBuilder.js" as CorrectionPromptBuilder
import "lib/ExerciseTypes.js" as ExerciseTypes
import "lib/ConsignesBuilder.js" as ConsignesBuilder
import "lib/CompetencyGrids.js" as CompetencyGrids
import "lib/Spellcheck.js" as Spellcheck
import "lib/CompetencyPromptBuilder.js" as CompetencyPromptBuilder
import "lib/CommentGuidePromptBuilder.js" as CommentGuidePromptBuilder
import "lib/ArchiveStore.js" as ArchiveStore
import "lib/CorrectionAssistantPromptBuilder.js" as CorrectionAssistantPromptBuilder
import "lib/EvalTemplatesStore.js" as EvalTemplatesStore
import "lib/CommentsBankStore.js" as CommentsBankStore
import "lib/QuestionnaireGrid.js" as QuestionnaireGrid
import "lib/QuestionnairePromptBuilder.js" as QuestionnairePromptBuilder
import "lib/ClassReport.js" as ClassReport
import "lib/BulletinTable.js" as BulletinTable
import "lib/DicteePromptBuilder.js" as DicteePromptBuilder
import "ui"

// GH Classes: one tab per class, weighted-random draw, group generation
// with incompatibility constraints, and an AI appreciation generator.
// "panel"-kind plugin (no bar-widget), following the same
// omarchy.dev-gallery/GalleryPanel.qml contract every other plugin in
// this author's GH* family uses — see ghgrilles-plugin's own Panel.qml
// header comment for the reasoning. `keepLoaded: true` (manifest) so a
// running appreciation-generation Process survives the window closing,
// same as GH Typst.
Item {
  id: root

  // ---- plugin lifecycle ----------------------------------------------------

  property bool closingFromHost: false
  property var shell: null

  function open(payloadJson) {
    root.closingFromHost = false
    window.visible = true
    Qt.callLater(function() { if (keyCatcher) keyCatcher.forceActiveFocus() })
    if (root.syncDir) root.runSync()
  }

  function close() {
    root.flushEvaluationFieldsIfPending()
    root.closingFromHost = true
    window.visible = false
    root.closingFromHost = false
  }

  function requestClose() {
    if (root.shell && typeof root.shell.hide === "function") root.shell.hide("io.github.gabrielharfield.ghclasses")
    else window.visible = false
  }

  // ---- theme ----------------------------------------------------------------

  readonly property color foreground: Color.foreground
  readonly property color background: Color.background
  readonly property color accent: Color.accent
  readonly property string fontFamily: Style.font.family
  // No theme token for "validated/success" exists in this shell (only
  // foreground/accent/urgent) — a literal green, legible on both light and
  // dark panel backgrounds, marks a grade Gabriel has clicked to validate.
  // Same rationale as GH Slide's own literal warningColor.
  readonly property color gradeValidatedColor: "#4c9a52"

  // ---- paths ------------------------------------------------------------

  readonly property string homeDir: Quickshell.env("HOME")
  readonly property string stateDir: root.homeDir + "/.local/state/omarchy/plugins/io.github.gabrielharfield.ghclasses"
  readonly property string classesPath: root.stateDir + "/classes.json"
  readonly property string settingsPath: root.stateDir + "/settings.json"
  readonly property string correctionsPath: root.stateDir + "/corrections.json"
  readonly property string correctionRunsDir: root.stateDir + "/corrections-runs"
  // Saved évaluation-creation presets (Gabriel, 2026-10-03) — see
  // lib/EvalTemplatesStore.js's header comment for why this is its own file,
  // synced the same way as classes.json rather than left inside
  // corrections.json.
  readonly property string evalTemplatesPath: root.stateDir + "/eval_templates.json"
  // "Commentaires" section's reusable phrase bank (Gabriel, 2026-10-08) —
  // see lib/CommentsBankStore.js's header comment. Own file + own
  // tombstones file, same split classes.json/eval_templates.json already
  // use, chained into the same runSync().
  readonly property string evalCommentsBankPath: root.stateDir + "/eval_comments_bank.json"
  readonly property string evalCommentsTombstonesPath: root.stateDir + "/eval_comments_tombstones.json"

  function expandHome(path) {
    var p = String(path || "").trim()
    if (p === "~") return root.homeDir
    if (p.indexOf("~/") === 0) return root.homeDir + p.slice(1)
    return p
  }

  Process {
    id: ensureDirsProc
    command: ["mkdir", "-p", root.stateDir]
  }
  Component.onCompleted: {
    ensureDirsProc.running = true
    spellcheckDictDiscoverProc.running = true
  }

  // ---- persisted: classes -------------------------------------------------

  property var classes: []

  FileView {
    id: classesFile
    path: root.classesPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: root.classes = Store.parseClasses(classesFile.text())
    onLoadFailed: root.classes = []
  }

  // Keeps one prior generation of classes.json around as a safety net
  // against a bad write — real per-student data (draw history, incompat
  // sets) lives only here, with no other undo mechanism. Best-effort:
  // the cp is skipped/fails harmlessly the very first time (nothing to
  // back up yet), and this only protects saves made through the app
  // itself, not the file being edited/replaced from outside it.
  property string _pendingClassesJson: ""

  function persistClasses() {
    root._pendingClassesJson = Store.serializeClasses(root.classes)
    backupClassesProc.command = ["cp", "-f", "--", root.classesPath, root.classesPath + ".bak"]
    backupClassesProc.running = false
    backupClassesProc.running = true
  }

  Process {
    id: backupClassesProc
    onExited: classesFile.setText(root._pendingClassesJson)
  }

  // ---- persisted: évaluation-creation templates ("modèles") --------------

  property var evalTemplates: []

  FileView {
    id: evalTemplatesFile
    path: root.evalTemplatesPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: root.evalTemplates = EvalTemplatesStore.parseTemplates(evalTemplatesFile.text())
    onLoadFailed: root.evalTemplates = []
  }

  function persistEvalTemplates() {
    evalTemplatesFile.setText(EvalTemplatesStore.serializeTemplates(root.evalTemplates))
  }

  // ---- persisted: "Commentaires" reusable phrase bank --------------------
  //
  // Same shape/idiom as GH Grilles' own criteria bank: { id, text, tag }
  // entries, tombstone-based deletion so a local delete doesn't get
  // silently re-imported by the next sync (see CommentsBankStore.js).

  property var evalCommentsBank: []

  FileView {
    id: evalCommentsBankFile
    path: root.evalCommentsBankPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: root.evalCommentsBank = CommentsBankStore.parseBank(evalCommentsBankFile.text())
    onLoadFailed: root.evalCommentsBank = []
  }

  function persistEvalCommentsBank() {
    evalCommentsBankFile.setText(CommentsBankStore.serializeBank(root.evalCommentsBank))
  }

  property var evalCommentsBankDeletedKeys: []

  FileView {
    id: evalCommentsTombstonesFile
    path: root.evalCommentsTombstonesPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: root.evalCommentsBankDeletedKeys = CommentsBankStore.parseTombstones(evalCommentsTombstonesFile.text())
    onLoadFailed: root.evalCommentsBankDeletedKeys = []
  }

  function persistEvalCommentsTombstones() {
    evalCommentsTombstonesFile.setText(CommentsBankStore.serializeTombstones(root.evalCommentsBankDeletedKeys))
  }

  function upsertEvalCommentToBank(text, tag) {
    root.evalCommentsBank = CommentsBankStore.upsertEntry(root.evalCommentsBank, text, tag)
    root.persistEvalCommentsBank()
    if (root.syncDir) root.runSync()
  }

  // "Modifier" in the bank popover: rewrites the text in place (same id and
  // tag). The OLD text is tombstoned so a sync can't re-import it from
  // another machine's bank as a second entry.
  function editEvalCommentsBankEntry(id, newText) {
    var target = null
    for (var i = 0; i < root.evalCommentsBank.length; i++) {
      if (root.evalCommentsBank[i].id === id) { target = root.evalCommentsBank[i]; break }
    }
    if (!target) return
    var next = CommentsBankStore.updateEntryText(root.evalCommentsBank, id, newText)
    var changed = false
    for (var j = 0; j < next.length; j++) if (next[j].id === id && next[j].text !== target.text) changed = true
    if (!changed) return
    root.evalCommentsBank = next
    root.persistEvalCommentsBank()
    root.evalCommentsBankDeletedKeys = CommentsBankStore.sanitizeTombstones(
      root.evalCommentsBankDeletedKeys.concat([CommentsBankStore.entryKey(target.text, target.tag)]))
    root.persistEvalCommentsTombstones()
    if (root.syncDir) root.runSync()
  }

  function deleteEvalCommentsBankEntry(id) {
    var target = null
    for (var i = 0; i < root.evalCommentsBank.length; i++) {
      if (root.evalCommentsBank[i].id === id) { target = root.evalCommentsBank[i]; break }
    }
    root.evalCommentsBank = CommentsBankStore.removeEntry(root.evalCommentsBank, id)
    root.persistEvalCommentsBank()
    if (target) {
      root.evalCommentsBankDeletedKeys = CommentsBankStore.sanitizeTombstones(
        root.evalCommentsBankDeletedKeys.concat([CommentsBankStore.entryKey(target.text, target.tag)]))
      root.persistEvalCommentsTombstones()
    }
    if (root.syncDir) root.runSync()
  }

  // ---- persisted: settings (last active class tab + sync folder) ----------

  property string activeClassId: ""
  property string syncDir: "" // "" = sync disabled
  // Panel-wide UI zoom (Gabriel, 2026-10-02) — same idea as GH Typst's
  // editor zoom, but scales the whole panel's content, not one editor
  // pane; for when he wants bigger text/controls without touching the
  // whole desktop's scale. See setUiZoom() and the zoomWrapper Item below.
  property real uiZoom: 1.0
  // Zoom shared by every popover (the panel zoom does not reach them);
  // persisted in settings.json.
  property real popoverZoom: 1.0
  // agent.md's path — global now, set once here rather than re-pointed at
  // for every évaluation (Gabriel, 2026-10-03). Local-only, like syncDir:
  // never synced (it's a filesystem path, meaningless on another machine).
  property string agentPath: ""

  FileView {
    id: settingsFile
    path: root.settingsPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: {
      var s = Store.parseSettings(settingsFile.text())
      root.activeClassId = s.activeClassId
      root.syncDir = s.syncDir
      root.uiZoom = s.uiZoom
      root.popoverZoom = s.popoverZoom
      root.agentPath = s.agentPath
      root.seedDefaultAgentPathIfEmpty()
    }
    onLoadFailed: {
      root.activeClassId = ""; root.syncDir = ""; root.uiZoom = 1.0; root.popoverZoom = 1.0; root.agentPath = ""
      root.seedDefaultAgentPathIfEmpty()
    }
  }

  // First run after agent.md became a global setting (Gabriel, 2026-10-03,
  // "tu peux importer mon agent.md... comme modèle pour moi") — seeds it
  // from the copy imported into stateDir once, rather than leaving the
  // field empty until he repoints it by hand. Only ever fires once: it
  // persists immediately, so agentPath is non-empty on every later load.
  function seedDefaultAgentPathIfEmpty() {
    if (root.agentPath !== "") return
    root.agentPath = root.stateDir + "/agent.md"
    root.persistSettings()
  }

  function persistSettings() {
    settingsFile.setText(Store.serializeSettings({ activeClassId: root.activeClassId, syncDir: root.syncDir, uiZoom: root.uiZoom, popoverZoom: root.popoverZoom, agentPath: root.agentPath }))
  }

  function setAgentPath(path) {
    var clean = root.expandHome(path).slice(0, 1024)
    if (clean === root.agentPath) return
    root.agentPath = clean
    root.persistSettings()
  }

  function setUiZoom(zoom) {
    root.uiZoom = Math.max(0.6, Math.min(2.5, Math.round(zoom * 10) / 10))
    root.persistSettings()
  }

  function setPopoverZoom(zoom) {
    root.popoverZoom = Math.max(0.6, Math.min(2.5, Math.round(zoom * 10) / 10))
    root.persistSettings()
  }

  function setSyncDir(dir) {
    var clean = root.expandHome(dir).slice(0, 1024)
    if (clean === root.syncDir) return
    root.syncDir = clean
    root.persistSettings()
  }

  // ---- sync settings popover ------------------------------------------------

  property bool syncSettingsOpen: false
  function openSyncSettings() { root.syncSettingsOpen = true }
  function closeSyncSettings() { root.syncSettingsOpen = false }
  function confirmSyncDir(dir) {
    root.setSyncDir(dir)
    root.syncSettingsOpen = false
    if (root.syncDir) root.runSync()
  }
  function clearSyncDir() {
    root.setSyncDir("")
    root.syncSettingsOpen = false
  }

  // ---- classes.json sync (additive merge via a user-chosen folder) --------
  //
  // Same shape as GH Grilles' own criteria-bank sync (mkdir the folder,
  // bounded-read its classes.json, merge, write the merged result to both
  // sides — a failed write to an unreachable folder is tolerated silently
  // since local state is already correct by then). The merge itself is
  // Store.mergeClasses(), which — unlike Grilles' plain array union —
  // reconciles mutable per-student draw history and respects a reset done
  // on either machine. See that function's own header comment for the full
  // reasoning, including the "class must be created once, then synced, not
  // re-imported independently on each machine" limitation.

  property bool syncInFlight: false
  property string _syncPendingDir: ""

  function runSync() {
    if (!root.syncDir || root.syncInFlight) return
    root.syncInFlight = true
    syncInFlightTimeout.restart()
    root._syncPendingDir = root.syncDir
    ensureSyncDirProc.command = ["mkdir", "-p", "--", root._syncPendingDir]
    ensureSyncDirProc.running = false
    ensureSyncDirProc.running = true
  }

  // Quickshell's FileView exposes no onSaveFailed signal, so a write to an
  // unreachable sync folder has no failure event to catch — this timer is
  // the fallback that still clears syncInFlight in that case, so one bad
  // sync folder can never permanently wedge every later sync attempt.
  Timer {
    id: syncInFlightTimeout
    interval: 8000
    repeat: false
    onTriggered: root.syncInFlight = false
  }

  // ---- chain stepping (Gabriel, 2026-11-21) ---------------------------
  // The four files are synced one after the other. Each step used to chain
  // into the next ONLY through its FileView's onSaved — but setText() emits
  // no onSaved when the content is identical to what is already on disk, so
  // the whole chain silently died at the first unchanged file (typically
  // eval_templates.json, almost never modified): the comments bank and the
  // bulletin table were practically never pushed. Now a step whose merged
  // text equals what it just read from the sync folder skips the write and
  // advances directly; a short fallback timer advances anyway if a write
  // never reports back. _syncNext is cleared on use, so onSaved / timer /
  // skip can race harmlessly (only the first one advances).
  property var _syncNext: null

  function syncAdvance() {
    var next = root._syncNext
    root._syncNext = null
    syncAdvanceTimer.stop()
    syncInFlightTimeout.restart()
    if (next) next()
  }

  function syncWriteOrSkip(fileView, name, text, remoteText, next) {
    fileView.path = root._syncPendingDir + "/" + name
    root._syncNext = next
    if (text === remoteText) { root.syncAdvance(); return }
    syncAdvanceTimer.restart()
    Qt.callLater(function() { fileView.setText(text) })
  }

  Timer {
    id: syncAdvanceTimer
    interval: 2500
    repeat: false
    onTriggered: root.syncAdvance()
  }

  Process {
    id: ensureSyncDirProc
    onExited: function(exitCode) {
      if (exitCode !== 0) { syncInFlightTimeout.stop(); root.syncInFlight = false; return }
      var cmd = Files.readCommand(root._syncPendingDir, "classes.json", 4194304, 5)
      if (!cmd) { syncInFlightTimeout.stop(); root.syncInFlight = false; return }
      syncReadProc.command = cmd
      syncReadProc.running = false
      syncReadProc.running = true
    }
  }

  Process {
    id: syncReadProc
    stdout: StdioCollector { id: syncReadOut; waitForEnd: true }
    onExited: function(exitCode) {
      var remoteClasses = Store.parseClasses(syncReadOut.text || "[]")
      var merged = Store.mergeClasses(root.classes, remoteClasses)
      root.classes = merged
      root.persistClasses()
      root.syncWriteOrSkip(syncWriteFile, "classes.json", Store.serializeClasses(merged), syncReadOut.text || "", root.runTemplatesSync)
    }
  }

  FileView {
    id: syncWriteFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    // classes.json done → chain into eval_templates.json rather than
    // clearing syncInFlight here (see runTemplatesSync() below) — one
    // "sync" action now covers both files.
    onSaved: root.syncAdvance()
  }

  // ---- eval_templates.json sync — plain union by id (see
  // EvalTemplatesStore.mergeTemplates()'s own header comment for why this
  // is simpler than classes.json's reconciliation) — chained after classes
  // sync above, same ensured directory, same syncInFlight flag.

  function runTemplatesSync() {
    var cmd = Files.readCommand(root._syncPendingDir, "eval_templates.json", 4194304, 5)
    if (!cmd) { syncInFlightTimeout.stop(); root.syncInFlight = false; return }
    syncTemplatesReadProc.command = cmd
    syncTemplatesReadProc.running = false
    syncTemplatesReadProc.running = true
  }

  Process {
    id: syncTemplatesReadProc
    stdout: StdioCollector { id: syncTemplatesReadOut; waitForEnd: true }
    onExited: function(exitCode) {
      var remoteTemplates = EvalTemplatesStore.parseTemplates(syncTemplatesReadOut.text || "[]")
      var merged = EvalTemplatesStore.mergeTemplates(root.evalTemplates, remoteTemplates)
      root.evalTemplates = merged
      root.persistEvalTemplates()
      root.syncWriteOrSkip(syncTemplatesWriteFile, "eval_templates.json", EvalTemplatesStore.serializeTemplates(merged), syncTemplatesReadOut.text || "", root.runCommentsBankSync)
    }
  }

  FileView {
    id: syncTemplatesWriteFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    // eval_templates.json done → chain into eval_comments_bank.json rather
    // than clearing syncInFlight here, same convention as classes.json
    // chaining into this file above.
    onSaved: root.syncAdvance()
  }

  // ---- eval_comments_bank.json sync — additive merge with tombstones (see
  // CommentsBankStore.mergeBanks()'s own header comment) — chained after
  // eval_templates.json sync above, same ensured directory, same
  // syncInFlight flag. Last step in the chain: clears syncInFlight itself.

  function runCommentsBankSync() {
    var cmd = Files.readCommand(root._syncPendingDir, "eval_comments_bank.json", 4194304, 5)
    if (!cmd) { syncInFlightTimeout.stop(); root.syncInFlight = false; return }
    syncCommentsBankReadProc.command = cmd
    syncCommentsBankReadProc.running = false
    syncCommentsBankReadProc.running = true
  }

  Process {
    id: syncCommentsBankReadProc
    stdout: StdioCollector { id: syncCommentsBankReadOut; waitForEnd: true }
    onExited: function(exitCode) {
      var remoteBank = CommentsBankStore.parseBank(syncCommentsBankReadOut.text || "[]")
      var merged = CommentsBankStore.mergeBanks(root.evalCommentsBank, remoteBank, root.evalCommentsBankDeletedKeys)
      root.evalCommentsBank = merged
      root.persistEvalCommentsBank()
      root.syncWriteOrSkip(syncCommentsBankWriteFile, "eval_comments_bank.json", CommentsBankStore.serializeBank(merged), syncCommentsBankReadOut.text || "", root.runBulletinSync)
    }
  }

  FileView {
    id: syncCommentsBankWriteFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    // bank done → chain into bulletin-table.json (last step of the chain).
    onSaved: root.syncAdvance()
  }

  // ---- bulletin-table.json sync — per-row last-write-wins (see
  // BulletinTable.merge()) — last step in the chain: clears syncInFlight.

  function runBulletinSync() {
    var cmd = Files.readCommand(root._syncPendingDir, "bulletin-table.json", 4194304, 5)
    if (!cmd) { syncInFlightTimeout.stop(); root.syncInFlight = false; return }
    syncBulletinReadProc.command = cmd
    syncBulletinReadProc.running = false
    syncBulletinReadProc.running = true
  }

  Process {
    id: syncBulletinReadProc
    stdout: StdioCollector { id: syncBulletinReadOut; waitForEnd: true }
    onExited: function(exitCode) {
      var remote = BulletinTable.parse(syncBulletinReadOut.text || "")
      var merged = BulletinTable.merge(root.bulletinState, remote)
      var changed = BulletinTable.serialize(merged) !== BulletinTable.serialize(root.bulletinState)
      root.bulletinState = merged
      if (changed) {
        root.bulletinRev++
        bulletinFile.setText(BulletinTable.serialize(merged))
      }
      root.syncWriteOrSkip(syncBulletinWriteFile, "bulletin-table.json", BulletinTable.serialize(merged), syncBulletinReadOut.text || "", root.syncChainDone)
    }
  }

  FileView {
    id: syncBulletinWriteFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root.syncAdvance()
  }

  // End of the chain: release the in-flight flag.
  function syncChainDone() { syncInFlightTimeout.stop(); root.syncInFlight = false }

  function activeClass() {
    var found = Store.findClass(root.classes, root.activeClassId)
    if (found) return found
    return root.classes.length > 0 ? root.classes[0] : null
  }

  function selectClass(id) {
    if (id === root.activeClassId) return
    root.flushEvaluationFieldsIfPending()
    root.activeClassId = id
    root.persistSettings()
    root.lastDraw = []
    root.lastGroups = []
    root.lastGroupsUnresolved = []
    root.appreciationStudentId = ""
    root.resetCorrectionDraft()
    root.evaluationStudentId = ""
    root.evalCopyFeedback = ""
    root.evalPdfExportedPath = ""
    root.evalPdfExportError = ""
    root.loadEvaluationFields()
  }

  property string activeFeatureTab: "tirage" // tirage | groupes | appreciations | corrections | evaluation | assistant | questionnaire | exercices

  // Every feature tab lives in the same ScrollView (siblings toggled by
  // `visible`), so they share one contentY. Leaving a long tab scrolled
  // far down (Corrections) for a shorter one kept that contentY — the
  // Flickable never clamps it when contentHeight shrinks — so the viewport
  // sat below the new content and the panel looked empty until scrolled
  // back up. Intermittent because it depends on how far down you were.
  // Fix: start every tab/class at the top, and clamp on any shrink
  // (zoom, collapsing sections, cleared results...).
  onActiveFeatureTabChanged: root.scrollPanelToTop()
  onActiveClassIdChanged: root.scrollPanelToTop()

  function scrollPanelToTop() {
    if (scrollArea && scrollArea.contentItem) scrollArea.contentItem.contentY = 0
  }

  function clampPanelScroll() {
    var f = scrollArea ? scrollArea.contentItem : null
    if (!f) return
    var maxY = Math.max(0, f.contentHeight - f.height)
    if (f.contentY > maxY) f.contentY = maxY
  }

  Connections {
    target: scrollArea ? scrollArea.contentItem : null
    function onContentHeightChanged() { root.clampPanelScroll() }
    function onHeightChanged() { root.clampPanelScroll() }
  }

  // ---- class creation (Paramètres) -----------------------------------------

  property bool classSettingsOpen: false
  property string classImportError: ""
  property bool classImporting: false
  property string _pendingClassName: ""

  function openClassSettings() { root.classImportError = ""; root.classSettingsOpen = true }
  function closeClassSettings() { root.classSettingsOpen = false }

  function requestCreateClass(name, path) {
    var cleanName = String(name || "").trim().slice(0, Store.MAX_CLASS_NAME_LEN)
    var cleanPath = root.expandHome(String(path || "").trim())
    if (!cleanName) { root.classImportError = "Donnez un nom à la classe."; return }
    if (!cleanPath) { root.classImportError = "Indiquez le chemin du fichier de la liste."; return }
    if (root.classes.length >= Store.MAX_CLASSES) { root.classImportError = "Nombre maximal de classes atteint."; return }
    root._pendingClassName = cleanName
    root.classImporting = true
    root.classImportError = ""
    rosterReadProc.command = ["head", "-c", "2097152", "--", cleanPath]
    rosterReadProc.running = false
    rosterReadProc.running = true
  }

  Process {
    id: rosterReadProc
    stdout: StdioCollector { id: rosterReadOut; waitForEnd: true }
    stderr: StdioCollector { id: rosterReadErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.classImporting = false
      if (exitCode !== 0) {
        root.classImportError = "Impossible de lire ce fichier : " + (rosterReadErr.text || "").slice(0, 300)
        return
      }
      var parsed = RosterParser.parseRoster(rosterReadOut.text, Store.MAX_STUDENTS)
      if (parsed.students.length === 0) {
        root.classImportError = "Aucun élève reconnu dans ce fichier (une ligne par élève, ex. \"DUPONT Marie\")."
        return
      }
      var students = parsed.students.map(function(s) {
        return { id: Store.makeId(), nom: s.nom, prenom: s.prenom, drawCount: 0, drawHistory: [] }
      })
      var newClass = {
        id: Store.makeId(),
        name: root._pendingClassName,
        createdAt: new Date().toISOString(),
        students: students,
        incompatibilities: [],
        lastResetAt: "",
        competencyIntitules: {},
        competencyWeights: {},
        competencyBaremeTotal: {}
      }
      root.classes = root.classes.concat([newClass])
      root.persistClasses()
      root.activeClassId = newClass.id
      root.persistSettings()
      root.classSettingsOpen = false
      if (classSettingsPopover) classSettingsPopover.clearDraft()
      if (root.syncDir) root.runSync()
    }
  }

  property string deleteClassPendingId: ""
  function requestDeleteClass(id) { root.deleteClassPendingId = id }
  function confirmDeleteClass() {
    var id = root.deleteClassPendingId
    root.classes = root.classes.filter(function(c) { return c.id !== id })
    root.persistClasses()
    if (root.activeClassId === id) {
      root.activeClassId = root.classes.length > 0 ? root.classes[0].id : ""
      root.persistSettings()
    }
    root.deleteClassPendingId = ""
    if (root.syncDir) root.runSync()
  }
  function cancelDeleteClass() { root.deleteClassPendingId = "" }
  function pendingDeleteClassName() {
    var c = Store.findClass(root.classes, root.deleteClassPendingId)
    return c ? c.name : ""
  }

  // ---- feature 1: tirage au sort -------------------------------------------

  property var lastDraw: []

  function performDraw() {
    var cls = root.activeClass()
    if (!cls || Draw.eligible(cls.students).length === 0) return
    var picks = Draw.pickThree(cls.students)
    var ids = picks.map(function(p) { return p.id })
    var updatedStudents = Draw.recordDraw(cls.students, ids, new Date().toISOString())
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: updatedStudents, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    var byId = {}
    updatedStudents.forEach(function(s) { byId[s.id] = s })
    root.lastDraw = ids.map(function(id) { return byId[id] })
    if (root.syncDir) root.runSync()
  }

  // "🚫 Exclure du tirage" (Gabriel, 2026-11-02): per-student opt-out of
  // the draw pool, e.g. a PAP-type aménagement — see Store.js's
  // drawExcluded schema comment.
  // Deliberately NOT shown anywhere on the tirage tab itself (Gabriel,
  // 2026-11-02): the panel is projected to the class during the draw, and
  // students must not learn that someone was taken out of the pool. Only
  // the popover, opened on purpose, lists who is excluded.
  property bool drawExclusionOpen: false
  function openDrawExclusion() { root.drawExclusionOpen = true }
  function closeDrawExclusion() { root.drawExclusionOpen = false }
  function setDrawExcluded(studentId, excluded) {
    var cls = root.activeClass()
    if (!cls) return
    var now = new Date().toISOString()
    var updatedStudents = cls.students.map(function(s) {
      if (s.id !== studentId) return s
      var out = {}
      Object.keys(s).forEach(function(k) { out[k] = s[k] })
      out.drawExcluded = !!excluded
      out.drawExcludedAt = now
      return out
    })
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: updatedStudents, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    if (root.syncDir) root.runSync()
  }

  // "🚫 Exclure des groupes" — same idea as the draw exclusion above, for the
  // Groupes tab (also projected: nothing is displayed there about it).
  property bool groupExclusionOpen: false
  function openGroupExclusion() { root.groupExclusionOpen = true }
  function closeGroupExclusion() { root.groupExclusionOpen = false }
  function setGroupExcluded(studentId, excluded) {
    var cls = root.activeClass()
    if (!cls) return
    var now = new Date().toISOString()
    var updatedStudents = cls.students.map(function(s) {
      if (s.id !== studentId) return s
      var out = {}
      Object.keys(s).forEach(function(k) { out[k] = s[k] })
      out.groupExcluded = !!excluded
      out.groupExcludedAt = now
      return out
    })
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: updatedStudents, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    if (root.syncDir) root.runSync()
  }

  property bool resetDrawsConfirmOpen: false
  function requestResetDraws() {
    var cls = root.activeClass()
    if (!cls || cls.students.length === 0) return
    root.resetDrawsConfirmOpen = true
  }
  function cancelResetDraws() { root.resetDrawsConfirmOpen = false }
  function confirmResetDraws() {
    var cls = root.activeClass()
    root.resetDrawsConfirmOpen = false
    if (!cls) return
    var resetStudents = cls.students.map(function(s) {
      // Bug found 2026-10-01: this used to omit competencyGrids/
      // competencyClearedAt entirely, silently wiping every student's
      // "Eval. Compétences" answers on a plain tirage reset — an unrelated
      // feature. Preserved explicitly now, same as every other field here.
      return { id: s.id, nom: s.nom, prenom: s.prenom, drawCount: 0, drawHistory: [], competencyGrids: s.competencyGrids, competencyClearedAt: s.competencyClearedAt, drawExcluded: s.drawExcluded, drawExcludedAt: s.drawExcludedAt, groupExcluded: s.groupExcluded, groupExcludedAt: s.groupExcludedAt }
    })
    var updated = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: resetStudents, incompatibilities: cls.incompatibilities, lastResetAt: new Date().toISOString(), competencyIntitules: cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updated)
    root.persistClasses()
    root.lastDraw = []
    if (root.syncDir) root.runSync()
  }

  property string pathBarMode: "" // "" | "exportStats"
  property string statsExportedPath: ""

  function slugify(s) {
    return String(s || "").toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/(^-|-$)/g, "") || "classe"
  }

  function exportStats() {
    var cls = root.activeClass()
    if (!cls || cls.students.length === 0) return
    root.pathBarMode = "exportStats"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/tirage-" + root.slugify(cls.name) + "-" + ts + ".csv"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function confirmPathEntry() {
    var path = pathBarField.text.trim()
    if (!path) return
    var mode = root.pathBarMode
    root.pathBarMode = ""
    if (mode === "exportStats") root.startStatsExport(path)
    else if (mode === "exportEvalPdf") root.startEvalPdfExport(path)
    else if (mode === "exportCompetencyPdf") root.startCompetencyPdfExport(path)
    else if (mode === "exportEvalGradesCsv") root.startEvalGradesCsvExport(path)
    else if (mode === "exportClassEvalPdf") root.startClassEvalPdfExport(path)
    else if (mode === "exportQuestionnairePdf") root.startQuestionnairePdfExport(path)
    else if (mode === "exportQuestionnaireCsv") root.startQuestionnaireCsvExport(path)
    else if (mode === "exportQuestionnaireClassPdf") root.startQuestionnaireClassPdfExport(path)
    else if (mode === "exportCompetencyCsv") root.startCompetencyCsvExport(path)
    else if (mode === "exportCompetencyClassPdf") root.startCompetencyClassPdfExport(path)
    else if (mode === "exportCompetencyReportPdf") root.startCompetencyReportPdfExport(path)
    else if (mode === "exportStudentReportPdf") root.startStudentReportPdfExport(path)
    else if (mode === "exportBulletinCsv") root.startBulletinCsvExport(path)
  }
  function cancelPathEntry() { root.pathBarMode = "" }

  function startStatsExport(destPath) {
    var cls = root.activeClass()
    if (!cls) return
    root.statsExportedPath = ""
    statsExportFile.path = destPath
    var csv = Draw.statsCsv(cls.students)
    Qt.callLater(function() { statsExportFile.setText(csv) })
  }

  FileView {
    id: statsExportFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root.statsExportedPath = statsExportFile.path
  }

  // ---- feature 2: groupes ---------------------------------------------------

  property int groupCount: 4
  property var lastGroups: []
  property var lastGroupsUnresolved: []
  property string groupsCopyFeedback: ""

  function generateGroupsForActiveClass() {
    var cls = root.activeClass()
    if (!cls) return
    var pool = cls.students.filter(function(s) { return !s.groupExcluded })
    if (pool.length === 0) return
    var result = Groups.generateGroups(pool, root.groupCount, cls.incompatibilities)
    root.lastGroups = result.groups
    root.lastGroupsUnresolved = result.unresolved
  }

  function copyGroups() {
    if (root.lastGroups.length === 0) return
    var lines = []
    root.lastGroups.forEach(function(g, i) {
      lines.push("Groupe " + (i + 1) + " :")
      g.forEach(function(s) { lines.push("  - " + Store.studentLabel(s)) })
      lines.push("")
    })
    groupsCopyProc.command = ["wl-copy", lines.join("\n")]
    groupsCopyProc.running = false
    groupsCopyProc.running = true
  }

  Process {
    id: groupsCopyProc
    onExited: function(exitCode) {
      root.groupsCopyFeedback = exitCode === 0 ? "Copié !" : "Échec de la copie."
      groupsCopyFeedbackTimer.restart()
    }
  }
  Timer { id: groupsCopyFeedbackTimer; interval: 2000; repeat: false; onTriggered: root.groupsCopyFeedback = "" }

  // Markdown variant for pasting straight into École Directe (n'accepte que
  // du markdown) — groups in bold, "NOM Prénom" with nom in caps and prénom
  // title-cased regardless of the roster's own stored casing.
  function copyGroupsMarkdown() {
    if (root.lastGroups.length === 0) return
    var lines = []
    root.lastGroups.forEach(function(g, i) {
      lines.push("**Groupe " + (i + 1) + "**")
      g.forEach(function(s) { lines.push("- " + Store.studentLabelFormatted(s)) })
      lines.push("")
    })
    groupsCopyProc.command = ["wl-copy", lines.join("\n").trim()]
    groupsCopyProc.running = false
    groupsCopyProc.running = true
  }

  property bool incompatOpen: false
  function openIncompat() { root.incompatOpen = true }
  function closeIncompat() { root.incompatOpen = false }

  function addIncompatibilitySet(ids) {
    var cls = root.activeClass()
    if (!cls || !ids || ids.length < 2) return
    if (cls.incompatibilities.length >= Store.MAX_INCOMPATIBILITY_SETS) return
    var updated = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: cls.students, incompatibilities: cls.incompatibilities.concat([ids]), lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updated)
    root.persistClasses()
    if (root.syncDir) root.runSync()
  }

  function removeIncompatibilitySet(index) {
    var cls = root.activeClass()
    if (!cls) return
    var list = cls.incompatibilities.slice()
    list.splice(index, 1)
    var updated = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: cls.students, incompatibilities: list, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updated)
    root.persistClasses()
    if (root.syncDir) root.runSync()
  }

  // ---- feature 3: appréciations ---------------------------------------------

  property string appreciationMode: "copies" // copies | bulletin
  property string maxCharsOption: "300"
  property bool generatingAppreciation: false
  property string appreciationResult: ""
  property string appreciationError: ""
  property string appreciationCopyFeedback: ""
  // Copie-only: which student the copied "commande" is attributed to (ex.
  // "CATIN Mathieu : appréciation générée"). Never used for bulletin mode.
  property string appreciationStudentId: ""

  function generateAppreciation() {
    var values = { methode: methodeField.text, contenu: contenuField.text, expression: expressionField.text }
    var prompt = PromptBuilder.buildAppreciationPrompt("copies", values, parseInt(root.maxCharsOption, 10))
    root.generatingAppreciation = true
    root.appreciationError = ""
    root.appreciationResult = ""
    appreciationProc.command = ClaudeRunner.buildCommand(prompt)
    appreciationProc.running = false
    appreciationProc.running = true
  }

  Process {
    id: appreciationProc
    stdout: StdioCollector { id: appreciationOut; waitForEnd: true }
    stderr: StdioCollector { id: appreciationErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.generatingAppreciation = false
      if (exitCode !== 0) {
        root.appreciationError = (appreciationErr.text || "Échec de la génération.").slice(0, 500)
        return
      }
      root.appreciationResult = (appreciationOut.text || "").trim()
    }
  }

  function resetAppreciationForm() {
    methodeField.text = ""
    contenuField.text = ""
    expressionField.text = ""
    root.appreciationResult = ""
    root.appreciationError = ""
    root.appreciationCopyFeedback = ""
    root.appreciationStudentId = ""
  }

  // Empty unless mode is "copies" and the selected id still matches a
  // student of the currently active class (guards against a stale
  // selection surviving a class switch).
  function selectedAppreciationStudentLabel() {
    if (root.appreciationMode !== "copies" || !root.appreciationStudentId) return ""
    var cls = root.activeClass()
    if (!cls) return ""
    for (var i = 0; i < cls.students.length; i++) {
      if (cls.students[i].id === root.appreciationStudentId) return Store.studentLabel(cls.students[i])
    }
    return ""
  }

  function copyAppreciation() {
    if (!root.appreciationResult) return
    var label = root.selectedAppreciationStudentLabel()
    var text = label ? (label + " : " + root.appreciationResult) : root.appreciationResult
    appreciationCopyProc.command = ["wl-copy", text]
    appreciationCopyProc.running = false
    appreciationCopyProc.running = true
  }

  Process {
    id: appreciationCopyProc
    onExited: function(exitCode) {
      root.appreciationCopyFeedback = exitCode === 0 ? "Copié !" : "Échec de la copie."
      appreciationCopyFeedbackTimer.restart()
    }
  }
  Timer { id: appreciationCopyFeedbackTimer; interval: 2000; repeat: false; onTriggered: root.appreciationCopyFeedback = "" }

  // ---- Bulletin: table of the whole class (Gabriel, 2026-11-18) ----------
  //
  // State lives in bulletin-table.json (local only, see BulletinTable.js).
  // bulletinRev is bumped ONLY when text changes from outside the text
  // fields (load, generation, reset) so the delegates re-read their value;
  // typing writes through bulletinSet() without bumping it, otherwise every
  // keystroke would rebuild the cells and steal focus.

  property var bulletinState: ({ model: "sonnet", maxChars: "300", classes: {} })
  property int bulletinRev: 0
  // Which bulletin-table cell has keyboard focus ("" = none) — fed to the
  // panel's key catcher so typing never triggers its shortcuts.
  property string bulletinFocusOwner: ""
  property bool bulletinGeneratingClass: false
  property string bulletinGeneratingStudentId: ""
  property string bulletinMessage: ""
  property string bulletinError: ""
  property var _bulletinRunIds: ({}) // position id → studentId, for the running class call
  property string _bulletinRunClassId: ""
  property string _bulletinRowClassId: ""
  readonly property string bulletinPath: root.stateDir + "/bulletin-table.json"
  readonly property bool bulletinBusy: root.bulletinGeneratingClass || root.bulletinGeneratingStudentId !== ""

  FileView {
    id: bulletinFile
    path: root.bulletinPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: { root.bulletinState = BulletinTable.parse(bulletinFile.text()); root.bulletinRev++ }
    onLoadFailed: root.bulletinState = BulletinTable.parse("")
  }

  // Debounced: a typing burst writes once.
  Timer { id: bulletinSaveTimer; interval: 700; repeat: false; onTriggered: root.persistBulletin() }
  function persistBulletin() {
    bulletinFile.setText(BulletinTable.serialize(root.bulletinState))
    if (root.syncDir) root.runSync()
  }

  function bulletinRow(studentId) {
    var cls = root.activeClass()
    if (!cls) return BulletinTable.emptyRow()
    var c = root.bulletinState.classes[cls.id]
    return (c && c.rows[studentId]) || BulletinTable.emptyRow()
  }

  function bulletinGet(studentId, key) { return root.bulletinRow(studentId)[key] || "" }

  // Silent write (no rev bump) — used by the text fields themselves.
  function bulletinSet(studentId, key, value) {
    var cls = root.activeClass()
    if (!cls) return
    var st = root.bulletinState
    if (!st.classes[cls.id]) st.classes[cls.id] = { rows: {} }
    var rows = st.classes[cls.id].rows
    if (!rows[studentId]) rows[studentId] = BulletinTable.emptyRow()
    if (rows[studentId][key] === value) return
    rows[studentId][key] = value
    rows[studentId].at = new Date().toISOString()
    bulletinSaveTimer.restart()
  }

  function bulletinSetModel(value) { root.bulletinState.model = value; root.persistBulletin() }
  function bulletinSetMaxChars(value) { root.bulletinState.maxChars = value; root.persistBulletin() }

  function bulletinRowLocked(studentId) { return BulletinTable.isLocked(root.bulletinRow(studentId)) }

  function bulletinClearAll() {
    var cls = root.activeClass()
    if (!cls) return
    root.bulletinState.classes[cls.id] = { rows: {}, clearedAt: new Date().toISOString() }
    root.bulletinMessage = ""
    root.bulletinError = ""
    root.bulletinRev++
    root.persistBulletin()
  }

  function bulletinErrorText(raw) {
    var kind = root.classifyCorrectionError(raw)
    if (kind === "quota") return "Quota Claude épuisé — réessaie plus tard. (" + String(raw || "").slice(0, 200) + ")"
    if (kind === "overload") return "Claude est surchargé — réessaie dans un moment."
    return String(raw || "Échec de la génération.").slice(0, 500)
  }

  function bulletinGenerateClass() {
    var cls = root.activeClass()
    if (!cls || root.bulletinBusy) return
    var entries = [], ids = {}
    var n = 0, skippedLocked = 0
    cls.students.forEach(function(s) {
      var row = root.bulletinRow(s.id)
      if (!BulletinTable.hasIndications(row)) return
      if (BulletinTable.isLocked(row)) { skippedLocked++; return }
      n++
      ids[String(n)] = s.id
      entries.push({ id: String(n), row: row })
    })
    if (entries.length === 0) {
      root.bulletinError = skippedLocked > 0
        ? "Toutes les lignes remplies ont une appréciation retouchée à la main (verrouillée) — utilise ↻ pour les refaire."
        : "Aucune ligne n'a d'indications (Travail / Comportement / Axe)."
      return
    }
    root.bulletinError = ""
    root.bulletinMessage = ""
    root._bulletinRunIds = ids
    root._bulletinRunClassId = cls.id
    root.bulletinGeneratingClass = true
    var prompt = BulletinTable.buildClassPrompt(entries, parseInt(root.bulletinState.maxChars, 10))
    bulletinClassProc.command = ClaudeRunner.buildCommand(prompt, { model: root.bulletinState.model })
    bulletinClassProc.running = false
    bulletinClassProc.running = true
  }

  Process {
    id: bulletinClassProc
    stdout: StdioCollector { id: bulletinClassOut; waitForEnd: true }
    stderr: StdioCollector { id: bulletinClassErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.bulletinGeneratingClass = false
      if (exitCode !== 0) {
        root.bulletinError = root.bulletinErrorText(bulletinClassErr.text || bulletinClassOut.text)
        return
      }
      var posIds = Object.keys(root._bulletinRunIds)
      var res = BulletinTable.parseClassOutput(bulletinClassOut.text, posIds)
      if (res.error) { root.bulletinError = res.error; return }
      var c = root.bulletinState.classes[root._bulletinRunClassId]
      if (!c) { root.bulletinState.classes[root._bulletinRunClassId] = { rows: {} }; c = root.bulletinState.classes[root._bulletinRunClassId] }
      var done = 0
      posIds.forEach(function(pid) {
        var sid = root._bulletinRunIds[pid]
        if (res.texts[pid] === undefined) return
        if (!c.rows[sid]) c.rows[sid] = BulletinTable.emptyRow()
        c.rows[sid].text = res.texts[pid]
        c.rows[sid].gen = res.texts[pid]
        c.rows[sid].at = new Date().toISOString()
        done++
      })
      root.bulletinRev++
      root.persistBulletin()
      root.bulletinMessage = done + " appréciation(s) générée(s)."
      if (res.missing.length > 0) root.bulletinError = res.missing.length + " élève(s) sans appréciation dans la réponse — relance-les avec ↻."
    }
  }

  function bulletinGenerateStudent(studentId) {
    var cls = root.activeClass()
    if (!cls || root.bulletinBusy) return
    var row = root.bulletinRow(studentId)
    if (!BulletinTable.hasIndications(row)) {
      root.bulletinError = "Cette ligne n'a pas d'indications (Travail / Comportement / Axe)."
      return
    }
    var others = []
    cls.students.forEach(function(s) {
      if (s.id === studentId) return
      var r = root.bulletinRow(s.id)
      if (r.text) others.push(r.text)
    })
    root.bulletinError = ""
    root.bulletinMessage = ""
    root._bulletinRowClassId = cls.id
    root.bulletinGeneratingStudentId = studentId
    var prompt = BulletinTable.buildStudentPrompt(row, parseInt(root.bulletinState.maxChars, 10), others)
    bulletinRowProc.command = ClaudeRunner.buildCommand(prompt, { model: root.bulletinState.model })
    bulletinRowProc.running = false
    bulletinRowProc.running = true
  }

  Process {
    id: bulletinRowProc
    stdout: StdioCollector { id: bulletinRowOut; waitForEnd: true }
    stderr: StdioCollector { id: bulletinRowErr; waitForEnd: true }
    onExited: function(exitCode) {
      var sid = root.bulletinGeneratingStudentId
      root.bulletinGeneratingStudentId = ""
      if (exitCode !== 0) {
        root.bulletinError = root.bulletinErrorText(bulletinRowErr.text || bulletinRowOut.text)
        return
      }
      var text = (bulletinRowOut.text || "").trim()
      if (!text) { root.bulletinError = "Réponse vide."; return }
      var c = root.bulletinState.classes[root._bulletinRowClassId]
      if (!c || !c.rows[sid]) return
      c.rows[sid].text = text
      c.rows[sid].gen = text
      c.rows[sid].at = new Date().toISOString()
      root.bulletinRev++
      root.persistBulletin()
    }
  }

  // Student-per-line copy, same "NOM Prénom : texte" shape as the Copie tab.
  function bulletinCopyAll() {
    var cls = root.activeClass()
    if (!cls) return
    var lines = []
    cls.students.forEach(function(s) {
      var t = root.bulletinGet(s.id, "text")
      if (t) lines.push(Store.studentLabel(s) + " : " + t)
    })
    if (lines.length === 0) return
    bulletinCopyProc.command = ["wl-copy", lines.join("\n")]
    bulletinCopyProc.running = false
    bulletinCopyProc.running = true
  }

  // Copy ONE appreciation (text only, no name) to paste into the school's
  // system.
  function bulletinCopyStudent(studentId) {
    var t = root.bulletinGet(studentId, "text")
    if (!t) { root.bulletinError = "Rien à copier : cette ligne n'a pas d'appréciation."; return }
    root.bulletinError = ""
    bulletinCopyProc.command = ["wl-copy", t]
    bulletinCopyProc.running = false
    bulletinCopyProc.running = true
  }

  // CSV of the whole table, same conventions as the other exports
  // (semicolons, quoted fields, path bar pre-filled in ~/Downloads).
  property string bulletinCsvExportedPath: ""

  function exportBulletinCsv() {
    var cls = root.activeClass()
    if (!cls || cls.students.length === 0) return
    root.pathBarMode = "exportBulletinCsv"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/bulletin-" + root.slugify(cls.name) + "-" + ts + ".csv"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function startBulletinCsvExport(destPath) {
    var cls = root.activeClass()
    if (!cls) return
    var lines = ["Nom;Prénom;Travail;Comportement;Axe de progression;Appréciation"]
    cls.students.slice().sort(function(a, b) { return a.nom.localeCompare(b.nom) }).forEach(function(s) {
      var r = root.bulletinRow(s.id)
      lines.push([s.nom, s.prenom, r.travail, r.comportement, r.axe, r.text].map(function(f) { return Draw.csvField(f) }).join(";"))
    })
    root.bulletinCsvExportedPath = ""
    bulletinCsvExportFile.path = destPath
    var csv = lines.join("\n") + "\n"
    Qt.callLater(function() { bulletinCsvExportFile.setText(csv) })
  }

  FileView {
    id: bulletinCsvExportFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: { root.bulletinCsvExportedPath = bulletinCsvExportFile.path; root.bulletinMessage = "CSV exporté : " + bulletinCsvExportFile.path }
  }

  Process {
    id: bulletinCopyProc
    onExited: function(exitCode) {
      root.bulletinMessage = exitCode === 0 ? "Copié !" : "Échec de la copie."
    }
  }

  // Placeholder for the "ajouter à la planche d'étiquettes" button — wired
  // up but inert until the physical label-sheet Typst template exists (see
  // conversation with Gabriel, 2026-09-05: waiting on the Amazon sheet he's
  // ordering to reverse-engineer its exact grid dimensions).
  property string labelSheetFeedback: ""
  function addAppreciationToLabelSheet() {
    root.labelSheetFeedback = "Bientôt disponible — en attente du gabarit d'étiquettes."
    labelSheetFeedbackTimer.restart()
  }
  Timer { id: labelSheetFeedbackTimer; interval: 2500; repeat: false; onTriggered: root.labelSheetFeedback = "" }

  // ---- feature 4: corrections ------------------------------------------
  //
  // One évaluation (devoir) at a time per class — creating a new one for a
  // class replaces the previous one (confirmed with Gabriel 2026-09-13).
  // State lives in its own corrections.json (NOT synced via GH Classes'
  // classes.json mechanism: an Evaluation is anchored to local filesystem
  // paths — dossier du devoir, copies PDF — that mean nothing on another
  // machine). The correction agent itself is a per-student headless Claude
  // Code run with file access (ClaudeRunner.buildFileCommand), triggered
  // one row at a time from the table and serialized through a small queue
  // so at most one such process ever runs at once.

  property var corrections: ({}) // { [classId]: Evaluation }

  FileView {
    id: correctionsFile
    path: root.correctionsPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onLoaded: root.corrections = CorrectionsStore.parseCorrections(correctionsFile.text())
    onLoadFailed: root.corrections = {}
  }

  function persistCorrections() {
    correctionsFile.setText(CorrectionsStore.serializeCorrections(root.corrections))
  }

  function currentCorrectionsClassId() {
    var cls = root.activeClass()
    return cls ? cls.id : ""
  }

  function activeEvaluation() {
    return CorrectionsStore.getEvaluation(root.corrections, root.currentCorrectionsClassId())
  }

  // Gabriel, 2026-10-03: "j'ai oublié de cocher court" — niveauDetail used
  // to be set once at creation with no way back short of recreating the
  // whole évaluation. Patches the live évaluation AND regenerates
  // consigne.md from its own stored fields (ConsignesBuilder.build(), same
  // call as at creation) — leaving the old text there would silently
  // contradict the fresh instruction CorrectionPromptBuilder.build() sends
  // directly for the next copy corrected, exactly the kind of inconsistency
  // this whole feature set has been trying to avoid. Circuit A (gridId set)
  // never reads niveauDetail/consigne.md at all — not offered there.
  function setEvaluationNiveauDetail(niveauDetail) {
    var classId = root.currentCorrectionsClassId()
    var ev = CorrectionsStore.getEvaluation(root.corrections, classId)
    if (!ev || ev.gridId || ev.niveauDetail === niveauDetail) return
    var updated = {}
    for (var k in ev) updated[k] = ev[k]
    updated.niveauDetail = niveauDetail
    root.corrections = CorrectionsStore.setEvaluation(root.corrections, classId, updated)
    root.persistCorrections()
    var consignesText = ConsignesBuilder.build({
      exerciseType: updated.exerciseType, natureEvaluation: updated.natureEvaluation, typeEvaluation: updated.typeEvaluation,
      dureeEpreuve: updated.dureeEpreuve, niveauClasse: updated.niveauClasse, bienveillance: updated.bienveillance,
      priseDeNotes: updated.priseDeNotes, completudeExigee: updated.completudeExigee,
      surinterpretation: updated.surinterpretation, niveauDetail: updated.niveauDetail,
      complements: updated.complements, notee: updated.notee, bareme: updated.bareme
    })
    correctionConsignesSaveFile.path = updated.consignesPath
    correctionConsignesSaveFile.setText(consignesText)
  }

  // Model/effort the correction agent runs with, per évaluation and changeable
  // at any time (Gabriel, 2026-10-15). Read from the run's own évaluation
  // (not the currently-displayed one — a run may outlive a class switch).
  function setEvaluationAgentOptions(model, effort) {
    var classId = root.currentCorrectionsClassId()
    var ev = CorrectionsStore.getEvaluation(root.corrections, classId)
    if (!ev) return
    root.corrections = CorrectionsStore.setEvaluation(root.corrections, classId, CorrectionsStore.withAgentOptions(ev, model, effort))
    root.persistCorrections()
  }

  function correctionRunAgentOpts() {
    var ctx = root._correctionRunContext
    var ev = ctx ? CorrectionsStore.getEvaluation(root.corrections, ctx.classId) : null
    return ev ? { model: ev.agentModel, effort: ev.agentEffort } : {}
  }

  function setCorrectionStudentPatch(classId, studentId, patch) {
    var ev = CorrectionsStore.getEvaluation(root.corrections, classId)
    if (!ev) return
    var updated = CorrectionsStore.withStudentPatch(ev, studentId, patch)
    root.corrections = CorrectionsStore.setEvaluation(root.corrections, classId, updated)
    root.persistCorrections()
  }

  // ---- creation form (draft fields, reset on class switch) ----
  //
  // consignes.md is no longer a path Gabriel points at or hand-writes: it's
  // generated from these fields (+ exerciseType's own fixed template, if any
  // — see ConsignesBuilder.js/ExerciseTypes.js) and written automatically
  // into correctionDraftFolder at creation time. The old, separate
  // "Assistant — Consignes" popover (ui/ConsignesWizardPopover.qml) is
  // retired from this flow — Gabriel, 2026-09-24.

  property string correctionDraftTitle: ""
  // Sujet/corrigé are no longer typed in — Gabriel, 2026-10-03: "sujet.pdf"
  // et "corrigé.pdf" doivent toujours être rangés sous ces noms exacts dans
  // le dossier du devoir ci-dessous, pour une bricole de moins. Derived in
  // requestCreateEvaluation() (sujet mandatory, corrigé only if the file
  // actually exists there — see correctionCorrigeCheckProc).
  property string correctionDraftFolder: ""
  property string correctionDraftExerciseType: ""
  // Which CompetencyGrids.GRIDS entry this évaluation will use — "" means
  // the older free-form single-shot pipeline (CorrectionPromptBuilder),
  // any other value switches this évaluation to the grid-first pipeline
  // (CompetencyPromptBuilder) for every student in it. See Gabriel,
  // 2026-09-27 — [[gh-corrections-plugin]].
  property string correctionDraftGridId: ""
  // { "<rowIndex>": points (0-10) } — distributed via the "⚖️ Répartir les
  // points" popover, only meaningful when correctionDraftGridId is set.
  property var correctionDraftWeights: ({})
  property bool correctionDraftWeightsPopoverOpen: false
  function openDraftWeightsPopover() { root.correctionDraftWeightsPopoverOpen = true }
  function closeDraftWeightsPopover() { root.correctionDraftWeightsPopoverOpen = false }
  function setDraftWeight(rowIndex, points) {
    var w = {}
    for (var k in root.correctionDraftWeights) w[k] = root.correctionDraftWeights[k]
    w[String(rowIndex)] = Math.max(0, Math.min(20, points))
    root.correctionDraftWeights = w
  }
  // Pipeline questionnaire (Gabriel, 2026-10-11). Volontairement un
  // sélecteur à part plutôt qu'une entrée de plus dans la liste des
  // grilles de compétences : un questionnaire n'a ni appréciation, ni
  // paliers, ni critères pondérés — presque tout le reste du formulaire
  // ci-dessous est hors de propos quand il est choisi, et le masquer est
  // plus honnête que de laisser Gabriel remplir des champs sans effet.
  property string correctionDraftPipeline: ""
  readonly property bool correctionDraftIsQuestionnaire: root.correctionDraftPipeline === "questionnaire"
  property string correctionDraftQuestionnaireConsignes: ""
  property int correctionDraftQuestionnaireBareme: 20
  // Résultat de la dernière lecture de grille.docx — alimenté par le
  // bouton "Vérifier la grille" ET par la création (même chemin de code),
  // pour que l'erreur la plus probable de ce pipeline (mauvais fichier,
  // tableau illisible) se voie avant d'avoir tout rempli.
  property var correctionDraftQuestionnaireGrid: null // { path, columns, rows }
  property string correctionDraftQuestionnaireError: ""
  property bool correctionDraftQuestionnaireReading: false

  property string correctionDraftNature: "tp_individuel"
  property string correctionDraftType: "formative"
  property int correctionDraftDuree: 60
  property string correctionDraftNiveauClasse: "1ere"
  property string correctionDraftGuideMode: "tout"
  property int correctionDraftBienveillance: 5
  property bool correctionDraftPriseDeNotes: false
  property bool correctionDraftCompletudeExigee: true
  property string correctionDraftSurinterpretation: "neutre"
  property string correctionDraftNiveauDetail: "moyen"
  property string correctionDraftComplements: ""
  // Which appreciation paragraphs CorrectionPromptBuilder.build() imposes —
  // see applyStructureDefaultsForType() for the per-exerciseType precoche.
  // Each has its own list of critères précis instead of a single free-text
  // consigne (Gabriel, 2026-10-03 — "j'ai envie de faire une liste de
  // compétences", peu de place dans un champ texte unique): [{ id, text }].
  property bool correctionDraftStructMethode: false
  property bool correctionDraftStructContenu: true
  property bool correctionDraftStructLangue: true
  property var correctionDraftMethodeCriteres: []
  property var correctionDraftContenuCriteres: []
  property var correctionDraftLangueCriteres: []
  // { "<critère id>": points out of 20 } — only shown/meaningful when
  // correctionDraftNotee is true; see CorrectionPromptBuilder.build()'s
  // weightedCriteres and Panel.qml's finalizeCorrectionSuccess().
  property var correctionDraftCriteriaPoints: ({})
  property bool correctionDraftNotee: true
  property string correctionDraftBareme: ""
  property string correctionDraftWritingMode: "manuscrit"
  property var correctionDraftWritingExceptions: []
  property string correctionCreateError: ""
  property bool correctionCreating: false
  property var _pendingCorrectionDraft: null
  property var _correctionValidateQueue: []

  function resetCorrectionDraft() {
    root.correctionDraftTitle = ""
    root.correctionDraftFolder = ""
    root.correctionDraftExerciseType = ""
    root.correctionDraftGridId = ""
    root.correctionDraftWeights = {}
    root.correctionDraftPipeline = ""
    root.correctionDraftQuestionnaireConsignes = ""
    root.correctionDraftQuestionnaireBareme = 20
    root.correctionDraftQuestionnaireGrid = null
    root.correctionDraftQuestionnaireError = ""
    root.correctionDraftQuestionnaireReading = false
    root.correctionDraftNature = "tp_individuel"
    root.correctionDraftType = "formative"
    root.correctionDraftDuree = 60
    root.correctionDraftNiveauClasse = "1ere"
    root.correctionDraftGuideMode = "tout"
    root.correctionDraftBienveillance = 5
    root.correctionDraftPriseDeNotes = false
    root.correctionDraftCompletudeExigee = true
    root.correctionDraftSurinterpretation = "neutre"
    root.correctionDraftNiveauDetail = "moyen"
    root.correctionDraftComplements = ""
    root.correctionDraftStructMethode = false
    root.correctionDraftStructContenu = true
    root.correctionDraftStructLangue = true
    root.correctionDraftMethodeCriteres = []
    root.correctionDraftContenuCriteres = []
    root.correctionDraftLangueCriteres = []
    root.correctionDraftCriteriaPoints = {}
    root.correctionDraftNotee = true
    root.correctionDraftBareme = ""
    root.correctionDraftWritingMode = "manuscrit"
    root.correctionDraftWritingExceptions = []
    root.correctionCreateError = ""
    root.correctionCreating = false
  }

  // ---- évaluation-creation wizard: critère lists (Méthode/Contenu/Langue) --
  // Gabriel, 2026-10-03: same add/remove-by-id shape as GH Grilles' own rows,
  // kept inline here rather than importing that plugin's TableGen/RowsList —
  // no tags/sections needed, just a flat list of short critère texts per
  // paragraph.

  function critereListFor(category) {
    if (category === "methode") return root.correctionDraftMethodeCriteres
    if (category === "contenu") return root.correctionDraftContenuCriteres
    return root.correctionDraftLangueCriteres
  }
  function setCritereListFor(category, list) {
    if (category === "methode") root.correctionDraftMethodeCriteres = list
    else if (category === "contenu") root.correctionDraftContenuCriteres = list
    else root.correctionDraftLangueCriteres = list
  }
  function addCritere(category, text) {
    var t = String(text || "").trim()
    if (!t) return
    root.setCritereListFor(category, root.critereListFor(category).concat([{ id: Store.makeId(), text: t }]))
  }
  function removeCritere(category, id) {
    root.setCritereListFor(category, root.critereListFor(category).filter(function(c) { return c.id !== id }))
    var points = {}
    for (var k in root.correctionDraftCriteriaPoints) if (k !== id) points[k] = root.correctionDraftCriteriaPoints[k]
    root.correctionDraftCriteriaPoints = points
  }
  function setCriterionPoints(id, points) {
    var map = {}
    for (var k in root.correctionDraftCriteriaPoints) map[k] = root.correctionDraftCriteriaPoints[k]
    // Whole points only — NumberField (the shared Ui widget behind this
    // field) is strictly int-typed (value/from/to/stepSize), no half-point
    // support, see Gabriel's 2026-10-03 crash report.
    map[id] = Math.round(Math.max(0, Math.min(20, points)))
    root.correctionDraftCriteriaPoints = map
  }

  // ---- évaluation-creation wizard: save/load as a reusable "modèle" -------
  // Gabriel, 2026-10-03: il enseigne 2 classes de 2nde + 3 de 1ère, et fait
  // souvent tourner le même petit exercice sur plusieurs d'entre elles — un
  // modèle évite de tout retaper à chaque classe. Ne capture QUE les champs
  // du wizard ci-dessus (voir EvalTemplatesStore.js) — jamais folder/sujet/
  // corrigé/agent, toujours propres à cette classe-ci et ce passage-ci.

  property string evalTemplateSaveName: ""

  function requestSaveEvalTemplate() {
    var t = EvalTemplatesStore.sanitizeTemplate({
      name: root.evalTemplateSaveName,
      exerciseType: root.correctionDraftExerciseType,
      gridId: root.correctionDraftGridId,
      natureEvaluation: root.correctionDraftNature,
      typeEvaluation: root.correctionDraftType,
      dureeEpreuve: root.correctionDraftDuree,
      niveauClasse: root.correctionDraftNiveauClasse,
      bienveillance: root.correctionDraftBienveillance,
      priseDeNotes: root.correctionDraftPriseDeNotes,
      completudeExigee: root.correctionDraftCompletudeExigee,
      surinterpretation: root.correctionDraftSurinterpretation,
      niveauDetail: root.correctionDraftNiveauDetail,
      structMethode: root.correctionDraftStructMethode,
      structContenu: root.correctionDraftStructContenu,
      structLangue: root.correctionDraftStructLangue,
      methodeCriteres: root.correctionDraftMethodeCriteres,
      contenuCriteres: root.correctionDraftContenuCriteres,
      langueCriteres: root.correctionDraftLangueCriteres,
      criteriaPoints: root.correctionDraftCriteriaPoints,
      notee: root.correctionDraftNotee,
      bareme: root.correctionDraftBareme,
      pipeline: root.correctionDraftPipeline,
      questionnaireConsignes: root.correctionDraftQuestionnaireConsignes,
      questionnaireBareme: root.correctionDraftQuestionnaireBareme
    })
    if (!t) return
    root.evalTemplates = root.evalTemplates.concat([t])
    root.persistEvalTemplates()
    root.evalTemplateSaveName = ""
    if (root.syncDir) root.runSync()
  }

  function applyEvalTemplate(id) {
    var t = EvalTemplatesStore.findTemplate(root.evalTemplates, id)
    if (!t) return
    root.correctionDraftExerciseType = t.exerciseType
    root.correctionDraftGridId = t.gridId
    root.correctionDraftNature = t.natureEvaluation
    root.correctionDraftType = t.typeEvaluation
    root.correctionDraftDuree = t.dureeEpreuve
    root.correctionDraftNiveauClasse = t.niveauClasse
    root.correctionDraftBienveillance = t.bienveillance
    root.correctionDraftPriseDeNotes = t.priseDeNotes
    root.correctionDraftCompletudeExigee = t.completudeExigee
    root.correctionDraftSurinterpretation = t.surinterpretation
    root.correctionDraftNiveauDetail = t.niveauDetail
    root.correctionDraftStructMethode = t.structMethode
    root.correctionDraftStructContenu = t.structContenu
    root.correctionDraftStructLangue = t.structLangue
    root.correctionDraftMethodeCriteres = t.methodeCriteres
    root.correctionDraftContenuCriteres = t.contenuCriteres
    root.correctionDraftLangueCriteres = t.langueCriteres
    root.correctionDraftCriteriaPoints = t.criteriaPoints
    root.correctionDraftNotee = t.notee
    root.correctionDraftBareme = t.bareme
    root.correctionDraftPipeline = t.pipeline === "questionnaire" ? "questionnaire" : ""
    root.correctionDraftQuestionnaireConsignes = t.questionnaireConsignes
    root.correctionDraftQuestionnaireBareme = t.questionnaireBareme
    // La grille est un fichier du dossier du devoir, jamais du modèle —
    // une lecture précédente n'a aucune raison de valoir pour ce
    // passage-ci.
    root.correctionDraftQuestionnaireGrid = null
    root.correctionDraftQuestionnaireError = ""
  }

  // Precoche la case "Méthode" seulement pour les types organisés en
  // axes/sous-parties (voir ExerciseTypes.usesPlanExtraction) — pour les
  // autres (questionnaire de lecture, contraction...), ce paragraphe n'a
  // rien d'organique à décrire. Contenu/Langue restent cochées dans tous
  // les cas : l'agent les remplit bien même sans consigne dédiée. Appelé au
  // choix du type d'exercice — écrase tout cochage manuel déjà fait, comme
  // un changement de type recommence le formulaire.
  function applyStructureDefaultsForType(exerciseType) {
    root.correctionDraftStructMethode = ExerciseTypes.usesPlanExtraction(exerciseType)
    root.correctionDraftStructContenu = true
    root.correctionDraftStructLangue = true
  }

  // ---- flatten the 3 critère lists (for notation + prompt building) -------
  // Fixed order (Méthode, puis Contenu, puis Langue), same order the prompt
  // lists them in — see CorrectionPromptBuilder.build(). weightsSource lets
  // callers pass either the live draft's points map or a persisted
  // évaluation's own criteriaPoints.
  function flattenCriteres(structMethode, methodeCriteres, structContenu, contenuCriteres, structLangue, langueCriteres) {
    var out = []
    if (structMethode) (methodeCriteres || []).forEach(function(c) { out.push({ label: "Méthode", id: c.id, text: c.text }) })
    if (structContenu !== false) (contenuCriteres || []).forEach(function(c) { out.push({ label: "Contenu", id: c.id, text: c.text }) })
    if (structLangue !== false) (langueCriteres || []).forEach(function(c) { out.push({ label: "Expression écrite", id: c.id, text: c.text }) })
    return out
  }

  function weightedCriteresFrom(flat, weightsSource) {
    var w = weightsSource || {}
    return flat.filter(function(c) { return Number(w[c.id] || 0) > 0 })
  }

  property string _correctionCorrigeCandidate: ""

  // ---- pipeline questionnaire : lecture de la grille de correction -----
  //
  // Deux processus argv (jamais de shell), comme partout ailleurs dans ce
  // fichier : un `find` borné pour retrouver le fichier de grille dans le
  // dossier du devoir, puis `unzip -p` (docx) ou `head -c` (md/txt) pour
  // en sortir le contenu. Le parsing, lui, est fait en JS
  // (QuestionnaireGrid.parse) — l'agent ne voit jamais le fichier, il
  // reçoit la liste d'items déjà extraite : voir l'en-tête de
  // lib/QuestionnaireGrid.js pour le pourquoi.
  //
  // Le même chemin de code sert au bouton "🔍 Vérifier la grille" du
  // wizard et à la création elle-même (_questionnaireReadForCreation) :
  // l'erreur la plus probable de ce pipeline est un mauvais fichier, et
  // elle doit se voir avant d'avoir rempli tout le formulaire — mais la
  // création ne doit jamais faire confiance à une vérification faite dix
  // minutes plus tôt sur un fichier qui a pu changer depuis.
  property bool _questionnaireReadForCreation: false
  property string _questionnaireGridPath: ""

  function startQuestionnaireGridRead(folder, forCreation) {
    var f = root.expandHome(folder).replace(/\/+$/, "")
    root._questionnaireReadForCreation = !!forCreation
    root.correctionDraftQuestionnaireError = ""
    if (!f) {
      root.correctionDraftQuestionnaireError = "Indiquez d'abord le dossier du devoir."
      if (forCreation) root.failQuestionnaireCreation(root.correctionDraftQuestionnaireError)
      root._questionnaireReadForCreation = false
      return
    }
    root.correctionDraftQuestionnaireReading = true
    questionnaireGridFindProc.command = [
      "timeout", "-k", "1", "10",
      "find", f, "-mindepth", "1", "-maxdepth", "1", "-type", "f",
      "(", "-iname", "grille.docx", "-o", "-iname", "grille.md", "-o", "-iname", "grille.txt", ")"
    ]
    questionnaireGridFindProc.running = false
    questionnaireGridFindProc.running = true
  }

  function failQuestionnaireGridRead(message) {
    root.correctionDraftQuestionnaireReading = false
    root.correctionDraftQuestionnaireGrid = null
    root.correctionDraftQuestionnaireError = String(message || "")
    if (root._questionnaireReadForCreation) root.failQuestionnaireCreation(root.correctionDraftQuestionnaireError)
    root._questionnaireReadForCreation = false
  }

  function failQuestionnaireCreation(message) {
    root.correctionCreating = false
    root._pendingCorrectionDraft = null
    root._correctionValidateQueue = []
    root.correctionCreateError = String(message || "")
  }

  Process {
    id: questionnaireGridFindProc
    stdout: StdioCollector { id: questionnaireGridFindOut; waitForEnd: true }
    onExited: function(exitCode) {
      var lines = String(questionnaireGridFindOut.text || "").split("\n")
      var found = {}
      for (var i = 0; i < lines.length; i++) {
        var path = lines[i].trim()
        if (!path) continue
        var base = path.slice(path.lastIndexOf("/") + 1).toLowerCase()
        if (found[base] === undefined) found[base] = path
      }
      // Priorité au .docx : c'est le format dans lequel Gabriel fabrique
      // ses fiches de correction (ONLYOFFICE), le .md/.txt n'est là que
      // comme solution de repli.
      var names = QuestionnaireGrid.GRID_FILENAMES
      var chosen = ""
      for (var n = 0; n < names.length; n++) if (found[names[n]]) { chosen = found[names[n]]; break }
      if (!chosen) {
        root.failQuestionnaireGridRead("Aucune grille trouvée dans le dossier du devoir — rangez-y votre fiche de correction sous le nom exact \"grille.docx\" (ou grille.md / grille.txt).")
        return
      }
      root._questionnaireGridPath = chosen
      var cmd = QuestionnaireGrid.isDocx(chosen)
        ? QuestionnaireGrid.readDocxCommand(chosen)
        : QuestionnaireGrid.readTextCommand(chosen)
      if (!cmd) { root.failQuestionnaireGridRead("Chemin de grille invalide."); return }
      questionnaireGridReadProc.command = cmd
      questionnaireGridReadProc.running = false
      questionnaireGridReadProc.running = true
    }
  }

  Process {
    id: questionnaireGridReadProc
    stdout: StdioCollector { id: questionnaireGridReadOut; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.failQuestionnaireGridRead("Impossible de lire " + root._questionnaireGridPath + " (fichier corrompu, ou .docx protégé ?).")
        return
      }
      var parsed = QuestionnaireGrid.parse(root._questionnaireGridPath, questionnaireGridReadOut.text || "")
      if (parsed.error) { root.failQuestionnaireGridRead(parsed.error); return }
      root.correctionDraftQuestionnaireReading = false
      root.correctionDraftQuestionnaireError = ""
      root.correctionDraftQuestionnaireGrid = {
        path: root._questionnaireGridPath, columns: parsed.columns, rows: parsed.rows
      }
      if (root._questionnaireReadForCreation) {
        root._questionnaireReadForCreation = false
        var d = root._pendingCorrectionDraft
        if (!d) return
        d.questionnaireGridPath = root._questionnaireGridPath
        d.questionnaireColumns = parsed.columns
        d.questionnaireRows = parsed.rows
        root.startCorrectionValidationChain()
      }
    }
  }

  function requestCreateEvaluation() {
    var classId = root.currentCorrectionsClassId()
    var cls = root.activeClass()
    if (!classId || !cls) { root.correctionCreateError = "Sélectionnez une classe."; return }
    var title = String(root.correctionDraftTitle || "").trim().slice(0, CorrectionsStore.MAX_TITLE_LEN)
    var folder = root.expandHome(root.correctionDraftFolder).replace(/\/+$/, "")
    var isQuestionnaire = root.correctionDraftIsQuestionnaire
    var usesGrid = !isQuestionnaire && root.correctionDraftGridId !== ""
    // Type d'exercice/surinterprétation/niveau de détail only feed
    // consigne.md, which the grid-first pipeline never reads (see Gabriel,
    // 2026-09-27) — not required, and consigne.md isn't generated at all,
    // when a grid is selected. Idem pour le pipeline questionnaire, qui
    // n'a ni consigne.md ni agent.md : ses seules consignes sont le texte
    // libre du wizard (Gabriel, 2026-10-11).
    if (!usesGrid && !isQuestionnaire && !root.correctionDraftExerciseType) { root.correctionCreateError = "Choisissez un type d'exercice."; return }
    if (!title) { root.correctionCreateError = "Donnez un titre au devoir."; return }
    if (!folder) { root.correctionCreateError = "Indiquez le dossier du devoir."; return }
    if (!isQuestionnaire && !root.agentPath) {
      root.correctionCreateError = "Indiquez le fichier agent.md par défaut via le bouton \"🔄 Synchro\" (en haut du panneau)."
      return
    }
    // sujet.pdf/corrigé.pdf doivent être rangés sous ces noms exacts dans le
    // dossier du devoir (Gabriel, 2026-10-03) — plus de champs à remplir à
    // la main. Sujet est obligatoire ; corrigé reste facultatif (ex. une
    // fiche de lecture où chaque élève a lu un livre différent) — son
    // existence est testée juste après, sans faire échouer la création s'il
    // est absent.
    var sujet = folder + "/sujet.pdf"
    var agent = root.expandHome(root.agentPath)
    var consignesText = (usesGrid || isQuestionnaire) ? "" : ConsignesBuilder.build({
      exerciseType: root.correctionDraftExerciseType,
      natureEvaluation: root.correctionDraftNature,
      typeEvaluation: root.correctionDraftType,
      dureeEpreuve: root.correctionDraftDuree,
      niveauClasse: root.correctionDraftNiveauClasse,
      bienveillance: root.correctionDraftBienveillance,
      priseDeNotes: root.correctionDraftPriseDeNotes,
      completudeExigee: root.correctionDraftCompletudeExigee,
      surinterpretation: root.correctionDraftSurinterpretation,
      niveauDetail: root.correctionDraftNiveauDetail,
      complements: root.correctionDraftComplements,
      notee: root.correctionDraftNotee,
      bareme: root.correctionDraftBareme
    })
    root._pendingCorrectionDraft = {
      classId: classId, title: title, folder: folder,
      sujet: sujet, corrige: "", agent: agent,
      consignesPath: folder + "/consigne.md", consignesText: consignesText,
      exerciseType: root.correctionDraftExerciseType,
      gridId: usesGrid ? root.correctionDraftGridId : "",
      criteriaWeights: root.correctionDraftWeights,
      pipeline: root.correctionDraftPipeline,
      questionnaireGridPath: "", questionnaireColumns: [], questionnaireRows: [],
      questionnaireConsignes: root.correctionDraftQuestionnaireConsignes,
      questionnaireBareme: root.correctionDraftQuestionnaireBareme,
      natureEvaluation: root.correctionDraftNature,
      typeEvaluation: root.correctionDraftType,
      dureeEpreuve: root.correctionDraftDuree,
      niveauClasse: root.correctionDraftNiveauClasse,
      guideMode: root.correctionDraftGuideMode,
      bienveillance: root.correctionDraftBienveillance,
      priseDeNotes: root.correctionDraftPriseDeNotes,
      completudeExigee: root.correctionDraftCompletudeExigee,
      surinterpretation: root.correctionDraftSurinterpretation,
      niveauDetail: root.correctionDraftNiveauDetail,
      complements: root.correctionDraftComplements,
      structMethode: root.correctionDraftStructMethode,
      structContenu: root.correctionDraftStructContenu,
      structLangue: root.correctionDraftStructLangue,
      methodeCriteres: root.correctionDraftMethodeCriteres,
      contenuCriteres: root.correctionDraftContenuCriteres,
      langueCriteres: root.correctionDraftLangueCriteres,
      criteriaPoints: root.correctionDraftCriteriaPoints,
      notee: root.correctionDraftNotee,
      bareme: root.correctionDraftBareme,
      writingMode: root.correctionDraftWritingMode, writingExceptions: root.correctionDraftWritingExceptions
    }
    root.correctionCreating = true
    root.correctionCreateError = ""
    // Questionnaire : la grille est relue MAINTENANT, jamais reprise
    // d'une vérification antérieure (le .docx a pu changer entre-temps) ;
    // la chaîne de validation habituelle reprend ensuite, à l'identique.
    if (isQuestionnaire) { root.startQuestionnaireGridRead(folder, true); return }
    root.startCorrectionValidationChain()
  }

  // Queue de validation commune aux trois pipelines : corrigé.pdf
  // (facultatif) d'abord, puis dossier/sujet/agent. Extraite de
  // requestCreateEvaluation() pour que le pipeline questionnaire puisse
  // s'y brancher APRÈS la lecture de sa grille (Gabriel, 2026-10-11).
  function startCorrectionValidationChain() {
    var d = root._pendingCorrectionDraft
    if (!d) return
    root._correctionCorrigeCandidate = d.folder + "/corrigé.pdf"
    correctionCorrigeCheckProc.command = ["test", "-f", root._correctionCorrigeCandidate]
    correctionCorrigeCheckProc.running = false
    correctionCorrigeCheckProc.running = true
  }

  // corrigé.pdf's existence is checked on its own, outside the mandatory
  // queue below: unlike dossier/sujet/agent, its ABSENCE isn't an error —
  // see requestCreateEvaluation().
  Process {
    id: correctionCorrigeCheckProc
    onExited: function(exitCode) {
      if (!root._pendingCorrectionDraft) return
      if (exitCode === 0) root._pendingCorrectionDraft.corrige = root._correctionCorrigeCandidate
      // Each path is checked with its own plain `test` invocation (argv
      // only, no shell) — chained one at a time rather than combined into a
      // single script string. consigne.md itself isn't checked here: it
      // doesn't exist yet (see finishCorrectionCreation() below, which checks
      // for a pre-existing file at that generated path before writing it).
      root._correctionValidateQueue = [
        { flag: "-d", path: root._pendingCorrectionDraft.folder },
        { flag: "-f", path: root._pendingCorrectionDraft.sujet }
      ]
      // agent.md n'est lu que par l'ancien pipeline libre — exiger son
      // existence pour un questionnaire ferait échouer la création sur un
      // fichier que l'agent n'ouvrira jamais.
      if (root._pendingCorrectionDraft.pipeline !== "questionnaire") {
        root._correctionValidateQueue = root._correctionValidateQueue.concat([
          { flag: "-f", path: root._pendingCorrectionDraft.agent }
        ])
      }
      root.runNextCorrectionValidation()
    }
  }

  function runNextCorrectionValidation() {
    if (root._correctionValidateQueue.length === 0) {
      // correctionCreating stays true through the consigne.md write below —
      // finalizeCorrectionCreation()/cancelCorrectionConsignesOverwrite()
      // clear it, so the "Créer l'évaluation" button can't be double-clicked
      // during that last async step.
      root.finishCorrectionCreation()
      return
    }
    var next = root._correctionValidateQueue[0]
    root._correctionValidateQueue = root._correctionValidateQueue.slice(1)
    correctionValidateProc.command = ["test", next.flag, next.path]
    correctionValidateProc.running = false
    correctionValidateProc.running = true
  }

  Process {
    id: correctionValidateProc
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.correctionCreating = false
        root._pendingCorrectionDraft = null
        root._correctionValidateQueue = []
        root.correctionCreateError = "Chemin(s) introuvable(s) — vérifiez le dossier du devoir (doit contenir sujet.pdf), et le fichier agent.md configuré dans les réglages."
        return
      }
      root.runNextCorrectionValidation()
    }
  }

  // ---- final step of évaluation creation: write the generated consigne.md
  // then persist the évaluation itself ------------------------------------
  // Same caution as classes.json/corrections.json — see
  // feedback_never-overwrite-plugin-state-for-testing: consigne.md's path is
  // computed from the dossier du devoir, which Gabriel could point at a
  // folder that already has one (ex. re-creating an évaluation after
  // deleting it) — `test -f` first, confirm only if something's already
  // there, same pattern as the old consignes wizard's save step.

  property bool correctionConsignesOverwriteConfirmOpen: false

  function finishCorrectionCreation() {
    var d = root._pendingCorrectionDraft
    if (!d) return
    // Grid-first évaluations never write consigne.md at all — skip the
    // existence check/overwrite dance entirely (Gabriel, 2026-09-27).
    if (d.gridId || d.pipeline === "questionnaire") { root.finalizeCorrectionCreation(); return }
    correctionConsignesExistsProc.command = ["test", "-f", d.consignesPath]
    correctionConsignesExistsProc.running = false
    correctionConsignesExistsProc.running = true
  }

  Process {
    id: correctionConsignesExistsProc
    onExited: function(exitCode) {
      if (exitCode === 0) root.correctionConsignesOverwriteConfirmOpen = true
      else root.finalizeCorrectionCreation()
    }
  }

  function cancelCorrectionConsignesOverwrite() {
    root.correctionConsignesOverwriteConfirmOpen = false
    root._pendingCorrectionDraft = null
    root.correctionCreating = false
    root.correctionCreateError = "Un fichier consigne.md existe déjà dans ce dossier — renommez-le ou déplacez-le avant de créer l'évaluation."
  }

  function finalizeCorrectionCreation() {
    var d = root._pendingCorrectionDraft
    root._pendingCorrectionDraft = null
    root.correctionConsignesOverwriteConfirmOpen = false
    root.correctionCreating = false
    if (!d) return
    var cls = Store.findClass(root.classes, d.classId)
    if (!cls) return
    if (!d.gridId && d.pipeline !== "questionnaire") {
      correctionConsignesSaveFile.path = d.consignesPath
      correctionConsignesSaveFile.setText(d.consignesText)
    }
    var studentIds = cls.students.map(function(s) { return s.id })
    var evaluation = CorrectionsStore.createEvaluation({
      title: d.title, folderPath: d.folder, sujetPath: d.sujet,
      corrigePath: d.corrige, consignesPath: d.consignesPath, agentPath: d.agent,
      studentIds: studentIds,
      writingMode: d.writingMode, writingExceptions: d.writingExceptions,
      exerciseType: d.exerciseType,
      gridId: d.gridId,
      criteriaWeights: d.criteriaWeights,
      natureEvaluation: d.natureEvaluation, typeEvaluation: d.typeEvaluation,
      dureeEpreuve: d.dureeEpreuve, niveauClasse: d.niveauClasse, guideMode: d.guideMode,
      bienveillance: d.bienveillance, priseDeNotes: d.priseDeNotes,
      completudeExigee: d.completudeExigee,
      surinterpretation: d.surinterpretation, niveauDetail: d.niveauDetail,
      complements: d.complements,
      structMethode: d.structMethode, structContenu: d.structContenu, structLangue: d.structLangue,
      methodeCriteres: d.methodeCriteres, contenuCriteres: d.contenuCriteres, langueCriteres: d.langueCriteres,
      criteriaPoints: d.criteriaPoints,
      notee: d.notee, bareme: d.bareme,
      pipeline: d.pipeline,
      questionnaireGridPath: d.questionnaireGridPath,
      questionnaireColumns: d.questionnaireColumns,
      questionnaireRows: d.questionnaireRows,
      questionnaireConsignes: d.questionnaireConsignes,
      questionnaireBareme: d.questionnaireBareme
    })
    root.corrections = CorrectionsStore.setEvaluation(root.corrections, d.classId, evaluation)
    root.persistCorrections()
    root.resetCorrectionDraft()
    root.refreshCorrectionCopies()
  }

  FileView {
    id: correctionConsignesSaveFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
  }

  property bool correctionReplaceConfirmOpen: false
  function requestNewEvaluation() { root.correctionReplaceConfirmOpen = true }
  function cancelNewEvaluation() { root.correctionReplaceConfirmOpen = false }
  function confirmNewEvaluation() {
    var classId = root.currentCorrectionsClassId()
    root.correctionReplaceConfirmOpen = false
    if (!classId) return
    // The évaluation in place is archived FIRST and only deleted once the
    // archive file is confirmed written (Gabriel, 2026-10-15) — if the
    // archive can't be written, nothing is replaced.
    if (CorrectionsStore.getEvaluation(root.corrections, classId)) { root.startArchive("replace"); return }
    root._completeReplaceEvaluation(classId)
  }

  function _completeReplaceEvaluation(classId) {
    root.corrections = CorrectionsStore.deleteEvaluation(root.corrections, classId)
    root.persistCorrections()
    root.resetCorrectionDraft()
  }

  // ---- archives (Gabriel, 2026-10-15) — see lib/ArchiveStore.js ----------
  //
  // Written to Dropbox (folder chosen by Gabriel). The payload goes through a
  // temp file in the state dir (FileView, atomic) and is then `cp`'d to the
  // archive folder by a Process whose exit code tells us whether it really
  // landed — FileView has no failure signal, and an evaluation's JSON is too
  // big to pass as a command-line argument.
  readonly property string correctionsArchiveDir: root.homeDir + "/Dropbox/Travail/Correction automatique/archives"
  readonly property string archiveTmpPath: root.stateDir + "/.archive-pending.json"
  property string archiveFeedback: ""
  property bool _archiveInFlight: false
  property string _archiveThen: ""        // "manual" | "replace" | "restore"
  property string _archiveClassId: ""
  property string _archiveDestPath: ""
  property var _pendingRestoreEvaluation: null
  property bool archivesPopoverOpen: false
  property var archiveEntries: []

  FileView {
    id: archiveTmpFile
    path: root.archiveTmpPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._archiveCopyToDest()
  }

  Timer {
    id: archiveTimeout
    interval: 10000
    repeat: false
    onTriggered: if (root._archiveInFlight) root._archiveFailed("L'archive n'a pas pu être écrite (délai dépassé).")
  }

  function startArchive(then) {
    if (root._archiveInFlight) return
    var classId = root.currentCorrectionsClassId()
    var ev = CorrectionsStore.getEvaluation(root.corrections, classId)
    if (!ev) { root.archiveFeedback = "Aucune évaluation à archiver pour cette classe."; return }
    var cls = Store.findClass(root.classes, classId)
    var now = new Date()
    root._archiveInFlight = true
    root._archiveThen = then
    root._archiveClassId = classId
    root._archiveDestPath = root.correctionsArchiveDir + "/" + ArchiveStore.buildFilename(classId, ev, now)
    root.archiveFeedback = "Archivage en cours…"
    archiveTimeout.restart()
    archiveTmpFile.setText(ArchiveStore.makePayload(classId, cls ? cls.name : "", ev, now))
  }

  function _archiveCopyToDest() {
    if (!root._archiveInFlight) return
    archiveCopyProc.command = ["sh", "-c", 'cp -- "$1" "$2" && test -s "$2"; r=$?; rm -f "$1"; exit $r', "_", root.archiveTmpPath, root._archiveDestPath]
    archiveCopyProc.running = false
    archiveCopyProc.running = true
  }

  Process {
    id: archiveCopyProc
    onExited: function(exitCode) {
      if (!root._archiveInFlight) return
      if (exitCode === 0) root._archiveSucceeded()
      else root._archiveFailed("Impossible d'écrire dans le dossier d'archives.")
    }
  }

  function _archiveSucceeded() {
    archiveTimeout.stop()
    var then = root._archiveThen
    var classId = root._archiveClassId
    var name = root._archiveDestPath.split("/").pop()
    root._archiveInFlight = false
    root._archiveThen = ""
    root.archiveFeedback = "✔ Archivé : " + name
    if (then === "replace") root._completeReplaceEvaluation(classId)
    else if (then === "restore") root._applyPendingRestore()
    if (root.archivesPopoverOpen) root.refreshArchiveList()
  }

  function _archiveFailed(message) {
    archiveTimeout.stop()
    var then = root._archiveThen
    root._archiveInFlight = false
    root._archiveThen = ""
    root._pendingRestoreEvaluation = null
    root.archiveFeedback = message + (then === "replace" ? " L'évaluation n'a PAS été remplacée." : (then === "restore" ? " Rien n'a été restauré." : ""))
  }

  function openArchivesPopover() {
    root.archivesPopoverOpen = true
    root.refreshArchiveList()
  }
  function closeArchivesPopover() { root.archivesPopoverOpen = false }

  function refreshArchiveList() {
    archiveListProc.command = ["sh", "-c", 'ls -1 -- "$1" 2>/dev/null', "_", root.correctionsArchiveDir]
    archiveListProc.running = false
    archiveListProc.running = true
  }

  Process {
    id: archiveListProc
    stdout: StdioCollector { id: archiveListOut; waitForEnd: true }
    onExited: function(exitCode) {
      var names = String(archiveListOut.text || "").split("\n").filter(function(n) { return n !== "" })
      root.archiveEntries = ArchiveStore.listFor(names, root.currentCorrectionsClassId())
    }
  }

  property string _restoreClassId: ""

  function requestRestoreArchive(file) {
    if (root._archiveInFlight) return
    root._restoreClassId = root.currentCorrectionsClassId()
    root.archiveFeedback = "Lecture de l'archive…"
    archiveReadProc.command = ["cat", "--", root.correctionsArchiveDir + "/" + file]
    archiveReadProc.running = false
    archiveReadProc.running = true
  }

  Process {
    id: archiveReadProc
    stdout: StdioCollector { id: archiveReadOut; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) { root.archiveFeedback = "Impossible de lire l'archive."; return }
      var parsed = ArchiveStore.parsePayload(archiveReadOut.text, root._restoreClassId)
      if (parsed.error) { root.archiveFeedback = parsed.error; return }
      var ev = CorrectionsStore.sanitizeEvaluation(parsed.evaluation)
      if (!ev) { root.archiveFeedback = "Archive invalide : évaluation inexploitable."; return }
      root._pendingRestoreEvaluation = ev
      // The évaluation currently in place (if any) is archived first.
      if (CorrectionsStore.getEvaluation(root.corrections, root._restoreClassId)) root.startArchive("restore")
      else root._applyPendingRestore()
    }
  }

  function _applyPendingRestore() {
    var ev = root._pendingRestoreEvaluation
    var classId = root._restoreClassId
    root._pendingRestoreEvaluation = null
    if (!ev || !classId) return
    root.corrections = CorrectionsStore.setEvaluation(root.corrections, classId, ev)
    root.persistCorrections()
    root.archiveFeedback = "✔ Évaluation restaurée : " + ev.title
  }

  // ---- rattachement des copies (matching folder contents to students) ----

  property bool correctionMatching: false

  function refreshCorrectionCopies() {
    var ev = root.activeEvaluation()
    if (!ev) return
    var cmd = CopyMatcher.listPdfCommand(ev.folderPath)
    if (!cmd) return
    root.correctionMatching = true
    correctionListProc.command = cmd
    correctionListProc.running = false
    correctionListProc.running = true
  }

  Process {
    id: correctionListProc
    stdout: StdioCollector { id: correctionListOut; waitForEnd: true }
    onExited: function(exitCode) {
      root.correctionMatching = false
      var classId = root.currentCorrectionsClassId()
      var cls = root.activeClass()
      var ev = CorrectionsStore.getEvaluation(root.corrections, classId)
      if (!cls || !ev) return
      var files = CopyMatcher.parseFileList(correctionListOut.text || "")
      var matches = CopyMatcher.matchCopies(files, cls.students)
      var updated = ev
      for (var i = 0; i < cls.students.length; i++) {
        var sid = cls.students[i].id
        if (matches[sid]) updated = CorrectionsStore.withStudentPatch(updated, sid, { copyPath: matches[sid], excluded: false })
      }
      root.corrections = CorrectionsStore.setEvaluation(root.corrections, classId, updated)
      root.persistCorrections()
    }
  }

  // ---- per-copy correction runs (queued, one Claude process at a time) --

  property var correctionQueue: [] // [{classId, studentId}, ...]
  property string correctionRunningStudentId: ""
  property var _correctionRunContext: null // {classId, studentId, runDir, appreciationPath, logPath}
  property string _correctionStderr: ""

  function requestCorrectStudent(studentId) {
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!classId || !ev) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    if (!entry.copyPath) return
    if (root.correctionRunningStudentId === studentId) return
    for (var i = 0; i < root.correctionQueue.length; i++) {
      if (root.correctionQueue[i].studentId === studentId) return
    }
    root.correctionQueue = root.correctionQueue.concat([{ classId: classId, studentId: studentId }])
    root.processCorrectionQueue()
  }

  // Quota / overload guard (Gabriel, 2026-10-27, bac blanc: ~94 copies in a
  // row). A transient "overloaded" error is retried twice after a pause; an
  // exhausted quota — or an overload that lasts — PAUSES the whole batch
  // instead of burning through the queue with a string of errors. Copies
  // already done are kept; "Reprendre" restarts only the missing ones.
  property bool correctionPaused: false
  property string correctionPauseReason: ""
  property bool _correctionRetryWait: false
  property var _correctionRetries: ({})

  // "quota" | "overload" | "" — read off the error text Claude Code prints.
  function classifyCorrectionError(message) {
    var m = String(message || "").toLowerCase()
    if (/usage limit|limit reached|rate.?limit|quota|credit balance|out of (extra )?usage|too many requests|\b429\b|session limit|weekly limit|limit will reset/.test(m)) return "quota"
    if (/overloaded|\b529\b|\b503\b|temporarily unavailable|service unavailable/.test(m)) return "overload"
    return ""
  }

  Timer {
    id: correctionRetryTimer
    interval: 60000
    repeat: false
    onTriggered: { root._correctionRetryWait = false; root.processCorrectionQueue() }
  }

  function pauseCorrectionBatch(reason) {
    root.correctionPaused = true
    root.correctionPauseReason = reason
  }

  function resumeCorrectionQueue() {
    root.correctionPaused = false
    root.correctionPauseReason = ""
    root._correctionRetries = ({})
    root._correctionRetryWait = false
    root.processCorrectionQueue()
  }

  // Gives up on the rest of a paused batch (the copy that failed stays in
  // error; nothing done is touched).
  function abandonPausedCorrectionBatch() {
    root.correctionPaused = false
    root.correctionPauseReason = ""
    root._correctionRetries = ({})
    root._correctionRetryWait = false
    correctionRetryTimer.stop()
    root.correctionQueue = []
  }

  function processCorrectionQueue() {
    if (root.correctionRunningStudentId !== "") return
    if (root.correctionPaused || root._correctionRetryWait) return
    if (root.correctionQueue.length === 0) return
    var next = root.correctionQueue[0]
    root.correctionQueue = root.correctionQueue.slice(1)
    root.startCorrectionRun(next.classId, next.studentId)
  }

  function startCorrectionRun(classId, studentId) {
    var ev = CorrectionsStore.getEvaluation(root.corrections, classId)
    var cls = Store.findClass(root.classes, classId)
    if (!ev || !cls) { root.processCorrectionQueue(); return }
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    if (!entry.copyPath) { root.processCorrectionQueue(); return }

    root.correctionRunningStudentId = studentId
    root.setCorrectionStudentPatch(classId, studentId, { status: "running", error: "" })

    var runId = Qt.formatDateTime(new Date(), "yyyyMMdd-hhmmss-zzz")
    var runDir = root.correctionRunsDir + "/" + ev.id + "/" + studentId + "-" + runId
    root._correctionRunContext = {
      classId: classId, studentId: studentId, runDir: runDir,
      appreciationPath: runDir + "/appreciation.typ", logPath: runDir + "/log.md",
      notesPath: runDir + "/notes.txt",
      // Anonymized copy of the student's PDF, read by Claude instead of the
      // original — the original's filename follows "NOM-Prénom-Classe.pdf"
      // (see CopyMatcher.js), which would otherwise be the only thing in
      // this whole run identifying the student to Anthropic's servers (the
      // prompt itself never names the student — see CorrectionPromptBuilder,
      // Gabriel, 2026-09-19). studentId in the run dir path above is an
      // opaque internal id, not the student's name, so it's fine as-is.
      anonymizedCopyPath: runDir + "/copie.pdf"
    }
    correctionMkdirProc.command = ["mkdir", "-p", "--", runDir]
    correctionMkdirProc.running = false
    correctionMkdirProc.running = true
  }

  Process {
    id: correctionMkdirProc
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.finalizeCorrectionError("Impossible de créer le dossier de travail de la correction.")
        return
      }
      root.copyCorrectionCopyForRun()
    }
  }

  // Rebuilds the student's original (name-bearing) PDF under an anonymous
  // filename inside the run's own directory, so that's what gets named in
  // the prompt/Read call sent to Claude — the original stays untouched on
  // disk for "👁 Voir la copie" and everything else. Deliberately a qpdf
  // page-by-page reconstruction rather than a plain `cp`: a straight copy
  // renames the file but carries over the PDF's own /Info metadata dict
  // verbatim (Title/Author/Producer...) — some scan/export tools populate
  // that from the original filename or a signed-in account name, which
  // would silently defeat the whole point of renaming the file. Verified
  // (Gabriel, 2026-09-19) that this reconstruction drops /Info entirely
  // (checked with qpdf --show-object=trailer + pdfinfo on a real copy)
  // while leaving the page count/content untouched.
  function copyCorrectionCopyForRun() {
    var ctx = root._correctionRunContext
    if (!ctx) return
    var ev = CorrectionsStore.getEvaluation(root.corrections, ctx.classId)
    var entry = ev ? CorrectionsStore.studentEntry(ev, ctx.studentId) : null
    if (!entry || !entry.copyPath) { root.finalizeCorrectionError("Copie introuvable pour cet élève."); return }
    correctionAnonymizeCopyProc.command = ["qpdf", "--empty", "--pages", entry.copyPath, "1-z", "--", ctx.anonymizedCopyPath]
    correctionAnonymizeCopyProc.running = false
    correctionAnonymizeCopyProc.running = true
  }

  Process {
    id: correctionAnonymizeCopyProc
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.finalizeCorrectionError("Impossible de préparer une copie anonymisée du fichier.")
        return
      }
      var ctx = root._correctionRunContext
      var ev = ctx ? CorrectionsStore.getEvaluation(root.corrections, ctx.classId) : null
      // gridId set → this évaluation uses the grid-first pipeline
      // (CompetencyPromptBuilder) instead of the older single-shot one —
      // see Gabriel, 2026-09-27, [[gh-corrections-plugin]].
      if (ev && ev.pipeline === "questionnaire") {
        root.startQuestionnairePageRender()
      } else if (ev && ev.gridId) {
        root.startCompetencyGridFill()
      } else {
        root.startCorrectionClaude()
      }
    }
  }

  function startCorrectionClaude() {
    var ctx = root._correctionRunContext
    if (!ctx) return
    var ev = CorrectionsStore.getEvaluation(root.corrections, ctx.classId)
    var cls = Store.findClass(root.classes, ctx.classId)
    if (!ev || !cls) { root.finalizeCorrectionError("Évaluation introuvable."); return }
    var student = null
    for (var i = 0; i < cls.students.length; i++) if (cls.students[i].id === ctx.studentId) student = cls.students[i]
    var entry = CorrectionsStore.studentEntry(ev, ctx.studentId)
    if (!student || !entry.copyPath) { root.finalizeCorrectionError("Copie introuvable pour cet élève."); return }

    // Computed from `ev` (the evaluation fetched for ctx.classId above),
    // not via root.studentWritingMode()/root.activeEvaluation() — this run
    // may finish after Gabriel has switched to another class, and those
    // helpers read whatever class is CURRENTLY active, not the one this
    // run belongs to.
    var isWritingException = ev.writingExceptions.indexOf(ctx.studentId) !== -1
    var writingMode = isWritingException
      ? (ev.writingMode === "manuscrit" ? "tapuscrit" : "manuscrit")
      : ev.writingMode

    var prompt = CorrectionPromptBuilder.build({
      sujetPath: ev.sujetPath, corrigePath: ev.corrigePath,
      consignesPath: ev.consignesPath, agentPath: ev.agentPath,
      copyPath: ctx.anonymizedCopyPath,
      writingMode: writingMode,
      addendum: entry.addendum,
      appreciationOutputPath: ctx.appreciationPath,
      logOutputPath: ctx.logPath,
      notesOutputPath: ctx.notesPath,
      exerciseType: ev.exerciseType,
      usesPlanExtraction: ExerciseTypes.usesPlanExtraction(ev.exerciseType),
      niveauDetail: ev.niveauDetail,
      niveauClasse: ev.niveauClasse,
      bienveillance: ev.bienveillance,
      structMethode: ev.structMethode,
      structContenu: ev.structContenu,
      structLangue: ev.structLangue,
      methodeCriteres: ev.methodeCriteres,
      contenuCriteres: ev.contenuCriteres,
      langueCriteres: ev.langueCriteres,
      notee: ev.notee,
      weightedCriteres: root.weightedCriteresFrom(
        root.flattenCriteres(ev.structMethode, ev.methodeCriteres, ev.structContenu, ev.contenuCriteres, ev.structLangue, ev.langueCriteres),
        ev.criteriaPoints)
    })

    root._correctionStderr = ""
    correctionPromptFile.path = ctx.runDir + "/prompt.txt"
    correctionPromptFile.setText(prompt)

    correctionProc.workingDirectory = ctx.runDir
    correctionProc.command = ClaudeRunner.buildFileCommand(prompt, root.correctionRunAgentOpts())
    correctionProc.running = false
    correctionProc.running = true
  }

  FileView {
    id: correctionPromptFile
    preload: false
    watchChanges: false
    atomicWrites: true
    printErrors: false
  }

  Process {
    id: correctionProc
    stderr: StdioCollector { id: correctionErrOut; waitForEnd: true; onStreamFinished: root._correctionStderr = text }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.finalizeCorrectionError(root._correctionStderr !== "" ? root._correctionStderr.slice(0, 500)
          : ("Claude Code s'est arrêté avec le code " + exitCode + "."))
        return
      }
      root.readCorrectionOutputs()
    }
  }

  property string _correctionAppreciationText: ""

  function readCorrectionOutputs() {
    var ctx = root._correctionRunContext
    if (!ctx) return
    correctionAppreciationReadFile.path = ctx.appreciationPath
  }

  FileView {
    id: correctionAppreciationReadFile
    watchChanges: false
    printErrors: false
    onLoaded: {
      root._correctionAppreciationText = correctionAppreciationReadFile.text()
      var ctx = root._correctionRunContext
      if (ctx) correctionLogReadFile.path = ctx.logPath
    }
    onLoadFailed: root.finalizeCorrectionError("Claude Code n'a pas produit le fichier d'appréciation attendu.")
  }

  property string _correctionLogText: ""

  FileView {
    id: correctionLogReadFile
    watchChanges: false
    printErrors: false
    onLoaded: {
      root._correctionLogText = correctionLogReadFile.text()
      var ctx = root._correctionRunContext
      if (ctx) correctionNotesReadFile.path = ctx.notesPath
    }
    onLoadFailed: {
      root._correctionLogText = ""
      var ctx = root._correctionRunContext
      if (ctx) correctionNotesReadFile.path = ctx.notesPath
    }
  }

  // notes.txt is optional in practice (a missing/unparseable file just
  // leaves all three grades blank via CorrectionPromptBuilder.parseGrades)
  // — never fails the whole correction the way a missing appreciation does.
  FileView {
    id: correctionNotesReadFile
    watchChanges: false
    printErrors: false
    onLoaded: root.finalizeCorrectionSuccess(root._correctionLogText, correctionNotesReadFile.text())
    onLoadFailed: root.finalizeCorrectionSuccess(root._correctionLogText, "")
  }

  function finalizeCorrectionSuccess(logTextRaw, notesTextRaw) {
    var ctx = root._correctionRunContext
    if (!ctx) return
    var ev = CorrectionsStore.getEvaluation(root.corrections, ctx.classId)
    var appreciation = (root._correctionAppreciationText || "").trim()
    var logTrim = String(logTextRaw || "").trim()
    var lisibilite = CorrectionPromptBuilder.parseLisibilite(notesTextRaw)
    // Weighted critères (Gabriel, 2026-10-03) → a deterministic note from
    // palier × points (CompetencyGrids.computeWeightedNote(), same function
    // the grid-first pipeline already uses — never the agent's own
    // arithmetic for a real grade), carried identically by all three named
    // grades so the rest of this function/the review UI doesn't need to
    // change shape. No weighted critère → the older free severe/neutre/
    // bienveillante proposal, unchanged.
    var weighted = ev ? root.weightedCriteresFrom(
      root.flattenCriteres(ev.structMethode, ev.methodeCriteres, ev.structContenu, ev.contenuCriteres, ev.structLangue, ev.langueCriteres),
      ev.criteriaPoints) : []
    var grades
    // Paliers attribués (Gabriel, 2026-10-03: "il faudrait qu'il indique
    // quel palier il a attribué à chacun des critères") — built from the
    // SAME parsed `checks` the note was computed from, never a second,
    // independent self-report by the agent: the log must always match
    // exactly what the note was actually calculated from.
    var palierLog = ""
    if (weighted.length > 0) {
      var checks = CorrectionPromptBuilder.parseCriteriaPaliers(notesTextRaw, weighted)
      var weights = {}
      weighted.forEach(function(c, idx) { weights[idx] = Number((ev.criteriaPoints || {})[c.id] || 0) })
      var pseudoGrid = { rows: weighted.map(function(c) { return { checkable: true, text: c.text } }) }
      var computed = CompetencyGrids.computeWeightedNote(pseudoGrid, checks, weights)
      grades = { severe: computed.severe, neutre: computed.severe, bienveillante: computed.bienveillante }
      var palierLines = ["## Paliers attribués"]
      weighted.forEach(function(c, idx) {
        var level = checks[idx]
        var label = (level === undefined || level === null) ? "non évalué" : ("Palier " + (level + 1) + "/4")
        palierLines.push("- [" + c.label + "] " + c.text + " : " + label)
      })
      palierLog = palierLines.join("\n")
    } else {
      grades = CorrectionPromptBuilder.parseGrades(notesTextRaw)
    }
    // An illisible copy always needs review, even if the agent's log
    // otherwise says RAS — Gabriel should never rely on an appreciation the
    // agent itself flagged as guesswork. The paliers breakdown is routine
    // info, not a vigilance signal — it's folded into the displayed log
    // text below but deliberately left OUT of needsReview, unlike the
    // "Plan restitué" section which does count (usesPlanExtraction, see
    // CorrectionPromptBuilder.build()).
    var vigilanceLog = (logTrim !== "" && logTrim.toUpperCase() !== "RAS") ? logTrim : ""
    var needsReview = vigilanceLog !== "" || lisibilite === "illisible"
    var displayedLog = palierLog ? (palierLog + (vigilanceLog ? "\n\n" + vigilanceLog : "")) : vigilanceLog
    root.setCorrectionStudentPatch(ctx.classId, ctx.studentId, {
      status: "done", appreciation: appreciation,
      log: displayedLog, needsReview: needsReview, error: "",
      reviewed: false, // a fresh (or re-run) correction always starts unreviewed
      grades: grades, selectedGrade: "", // fresh grades need a fresh validation
      addendum: "", // one-shot: consumed by the run that just succeeded
      logItemStates: {}, // a fresh log has different items at each index — old per-item triage no longer applies
      lisibilite: lisibilite
    })
    root._correctionRunContext = null
    root.correctionRunningStudentId = ""
    root.processCorrectionQueue()
  }

  function finalizeCorrectionError(message) {
    var ctx = root._correctionRunContext
    var kind = ctx ? root.classifyCorrectionError(message) : ""
    var retried = false
    var paused = false
    if (ctx && kind !== "") {
      var tries = root._correctionRetries[ctx.studentId] || 0
      var again = { classId: ctx.classId, studentId: ctx.studentId }
      if (kind === "overload" && tries < 2) {
        // Transient overload: same copy again after a pause.
        var retries = root._correctionRetries
        retries[ctx.studentId] = tries + 1
        root._correctionRetries = retries
        root.correctionQueue = [again].concat(root.correctionQueue)
        root._correctionRetryWait = true
        correctionRetryTimer.restart()
        retried = true
      } else {
        // Quota exhausted, or overload that lasts: pause the batch, keep this
        // copy at the head of the queue for the resumption.
        root.correctionQueue = [again].concat(root.correctionQueue)
        root.pauseCorrectionBatch(kind === "quota"
          ? "Quota Claude épuisé ou limite atteinte. Les copies déjà corrigées sont conservées ; « Reprendre » relancera les copies restantes."
          : "Claude est surchargé depuis plusieurs essais. Les copies déjà corrigées sont conservées ; « Reprendre » relancera les copies restantes.")
        paused = true
      }
    }
    if (ctx) {
      var note = retried ? "Claude surchargé — nouvel essai automatique dans 1 minute."
        : paused ? "Lot en pause (quota ou surcharge) — cette copie sera relancée à la reprise."
        : String(message || "").slice(0, 500)
      root.setCorrectionStudentPatch(ctx.classId, ctx.studentId, { status: "error", error: note })
    }
    root._correctionRunContext = null
    root._competencyGrid = null
    root.correctionRunningStudentId = ""
    root.processCorrectionQueue()
  }

  // A "running" status that survived an omarchy-restart-shell (or a crash /
  // out-of-tokens interruption) has no run behind it any more: the context
  // that cancelCorrectionRun() relies on lived in memory only, so "⏹ Stopper"
  // did nothing and the copy stayed "en cours" forever (Gabriel, 2026-10-19,
  // Daniel SUN). With no run context, any "running" entry of the active
  // évaluation is such an orphan — put it back to an error state.
  function releaseOrphanRunningCorrections() {
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!classId || !ev) return
    for (var sid in ev.students) {
      if (ev.students[sid].status === "running")
        root.setCorrectionStudentPatch(classId, sid, { status: "error", error: "Correction interrompue." })
    }
  }

  // Gabriel, 2026-09-27: launching a batch of corrections had no way to
  // stop it short of killing the underlying `claude` process by hand
  // outside the app — this button-facing function does the same thing the
  // supported way. `Process.running = false` is this codebase's own
  // established "stop it" idiom (already used everywhere else to reset a
  // Process before reusing it for a new command) — setting it on all the
  // pipeline's Process elements is safe even for the ones currently idle.
  // Unlike finalizeCorrectionError(), this ALSO empties the queue: a
  // correction Gabriel stopped on purpose must not silently cascade into
  // the next one, which is exactly what bit him here (killing one process
  // by hand just let the next queued copy start automatically).
  function cancelCorrectionRun() {
    correctionMkdirProc.running = false
    correctionAnonymizeCopyProc.running = false
    correctionProc.running = false
    competencyFillProc.running = false
    questionnaireFillProc.running = false
    questionnairePdfInfoProc.running = false
    questionnaireRenderProc.running = false
    questionnaireImagesListProc.running = false
    competencyBulletsProc.running = false
    competencySummaryProc.running = false
    var ctx = root._correctionRunContext
    if (ctx) root.setCorrectionStudentPatch(ctx.classId, ctx.studentId, { status: "error", error: "Correction annulée." })
    else root.releaseOrphanRunningCorrections()
    root._correctionRunContext = null
    root._competencyGrid = null
    root.correctionRunningStudentId = ""
    root.correctionQueue = []
    root.abandonPausedCorrectionBatch()
  }

  // ---- questionnaire pipeline (Gabriel, 2026-10-11) ----------------------
  //
  // UN SEUL appel headless, en lecture seule (ClaudeRunner.buildCheckCommand,
  // --allowedTools Read), branché sur la même file/mkdir/anonymisation que
  // les deux autres pipelines. Contrairement au pipeline grille, il n'y a
  // pas de second appel : il n'y a pas d'appréciation à rédiger. Et
  // contrairement aux deux autres, l'agent ne propose aucune note — le
  // total et la règle de trois sont faits ici par
  // QuestionnaireGrid.computeNote(), à partir des seules cases qu'il a
  // cochées.
  // ---- découpe de la copie en demi-pages avant lecture -----------------
  //
  // Gabriel, 2026-10-11, constat du test manuel : à la résolution d'une
  // page A4 entière, une copie manuscrite se lit mal — il a fallu
  // découper en demi-pages à 300 dpi pour déchiffrer sans hésiter. Or
  // l'outil Read redimensionne chaque image reçue à une taille fixe :
  // envoyer une page entière en 300 dpi ne change donc rien, c'est la
  // DÉCOUPE qui double la résolution utile, pas le dpi demandé.
  //
  // L'agent tournant en lecture seule, il ne peut pas découper lui-même
  // (ce serait Bash) : le plugin le fait pour lui, ici, avec les outils
  // poppler déjà utilisés ailleurs dans ce fichier (qpdf pour
  // l'anonymisation). Un recouvrement de quelques pour cent évite qu'une
  // ligne tombant pile sur la coupe soit perdue des deux côtés.
  //
  // Tout échec de cette étape est NON BLOQUANT : on retombe sur le PDF
  // lui-même, que l'agent sait lire — une copie lue un peu moins bien
  // vaut mieux qu'une correction qui échoue.
  readonly property int questionnaireRenderDpi: 200
  readonly property real questionnaireHalfOverlap: 0.04
  property var _questionnairePageImages: []

  function startQuestionnairePageRender() {
    var ctx = root._correctionRunContext
    if (!ctx) return
    root._questionnairePageImages = []
    questionnairePdfInfoProc.command = ["timeout", "-k", "1", "20", "pdfinfo", ctx.anonymizedCopyPath]
    questionnairePdfInfoProc.running = false
    questionnairePdfInfoProc.running = true
  }

  Process {
    id: questionnairePdfInfoProc
    stdout: StdioCollector { id: questionnairePdfInfoOut; waitForEnd: true }
    onExited: function(exitCode) {
      var ctx = root._correctionRunContext
      if (!ctx) return
      var m = String(questionnairePdfInfoOut.text || "").match(/Page size:\s*([0-9.]+)\s*x\s*([0-9.]+)\s*pts/)
      if (exitCode !== 0 || !m) { root.startQuestionnaireFill(); return }
      var dpi = root.questionnaireRenderDpi
      var wPx = Math.round(Number(m[1]) / 72 * dpi)
      var hPx = Math.round(Number(m[2]) / 72 * dpi)
      if (!(wPx > 0 && hPx > 0)) { root.startQuestionnaireFill(); return }
      var overlap = Math.round(hPx * root.questionnaireHalfOverlap)
      var topH = Math.round(hPx / 2) + overlap
      var botY = Math.max(0, Math.round(hPx / 2) - overlap)
      root._questionnaireRenderPlan = [
        { prefix: ctx.runDir + "/haut", y: 0, h: topH },
        { prefix: ctx.runDir + "/bas", y: botY, h: hPx - botY }
      ]
      root._questionnaireRenderWidth = wPx
      root.runNextQuestionnaireRender()
    }
  }

  property var _questionnaireRenderPlan: []
  property int _questionnaireRenderWidth: 0

  function runNextQuestionnaireRender() {
    var ctx = root._correctionRunContext
    if (!ctx) return
    if (root._questionnaireRenderPlan.length === 0) { root.listQuestionnairePageImages(); return }
    var next = root._questionnaireRenderPlan[0]
    root._questionnaireRenderPlan = root._questionnaireRenderPlan.slice(1)
    questionnaireRenderProc.command = [
      "timeout", "-k", "1", "120",
      "pdftoppm", "-r", String(root.questionnaireRenderDpi), "-png",
      "-x", "0", "-y", String(next.y),
      "-W", String(root._questionnaireRenderWidth), "-H", String(next.h),
      "--", ctx.anonymizedCopyPath, next.prefix
    ]
    questionnaireRenderProc.running = false
    questionnaireRenderProc.running = true
  }

  Process {
    id: questionnaireRenderProc
    onExited: function(exitCode) {
      if (exitCode !== 0) { root._questionnairePageImages = []; root.startQuestionnaireFill(); return }
      root.runNextQuestionnaireRender()
    }
  }

  function listQuestionnairePageImages() {
    var ctx = root._correctionRunContext
    if (!ctx) return
    questionnaireImagesListProc.command = [
      "timeout", "-k", "1", "10",
      "find", ctx.runDir, "-mindepth", "1", "-maxdepth", "1", "-type", "f", "-name", "*.png"
    ]
    questionnaireImagesListProc.running = false
    questionnaireImagesListProc.running = true
  }

  Process {
    id: questionnaireImagesListProc
    stdout: StdioCollector { id: questionnaireImagesListOut; waitForEnd: true }
    onExited: function(exitCode) {
      // pdftoppm numérote "<prefix>-1.png", "<prefix>-01.png"… selon le
      // nombre de pages : on retrie donc sur le numéro extrait, pas sur
      // la chaîne, puis on entrelace haut/bas page par page pour que
      // l'agent lise la copie dans l'ordre où elle a été écrite.
      var lines = String(questionnaireImagesListOut.text || "").split("\n")
      var byPage = {}
      for (var i = 0; i < lines.length; i++) {
        var path = lines[i].trim()
        if (!path) continue
        var m = path.match(/\/(haut|bas)-0*([0-9]+)\.png$/)
        if (!m) continue
        var page = Number(m[2])
        if (!byPage[page]) byPage[page] = {}
        byPage[page][m[1]] = path
      }
      var pages = Object.keys(byPage).map(Number).sort(function(a, b) { return a - b })
      var out = []
      for (var p = 0; p < pages.length; p++) {
        var entry = byPage[pages[p]]
        if (entry.haut) out.push({ label: "page " + pages[p] + ", moitié haute", path: entry.haut })
        if (entry.bas) out.push({ label: "page " + pages[p] + ", moitié basse", path: entry.bas })
      }
      root._questionnairePageImages = out
      root.startQuestionnaireFill()
    }
  }

  function startQuestionnaireFill() {
    var ctx = root._correctionRunContext
    if (!ctx) return
    var ev = CorrectionsStore.getEvaluation(root.corrections, ctx.classId)
    if (!ev) { root.finalizeCorrectionError("Évaluation introuvable."); return }
    if (!ev.questionnaireRows || ev.questionnaireRows.length === 0) {
      root.finalizeCorrectionError("Aucun item dans la grille de cette évaluation — recréez-la après avoir corrigé le fichier de grille.")
      return
    }
    var entry = CorrectionsStore.studentEntry(ev, ctx.studentId)
    var isWritingException = ev.writingExceptions.indexOf(ctx.studentId) !== -1
    var writingMode = isWritingException
      ? (ev.writingMode === "manuscrit" ? "tapuscrit" : "manuscrit")
      : ev.writingMode

    var prompt = QuestionnairePromptBuilder.buildFillPrompt({
      copyPath: ctx.anonymizedCopyPath,
      writingMode: writingMode,
      sujetPath: ev.sujetPath,
      corrigePath: ev.corrigePath,
      niveauClasse: ev.niveauClasse,
      columns: ev.questionnaireColumns,
      rows: ev.questionnaireRows,
      consignes: ev.questionnaireConsignes,
      addendum: entry.addendum,
      pageImages: root._questionnairePageImages
    })
    // Écrit à côté des sorties du run comme les autres pipelines — c'est
    // ce qui permet de relire après coup ce qui a réellement été envoyé.
    correctionPromptFile.path = ctx.runDir + "/prompt.txt"
    correctionPromptFile.setText(prompt)

    questionnaireFillProc.command = ClaudeRunner.buildCheckCommand(prompt, root.correctionRunAgentOpts())
    questionnaireFillProc.running = false
    questionnaireFillProc.running = true
  }

  Process {
    id: questionnaireFillProc
    stdout: StdioCollector { id: questionnaireFillOut; waitForEnd: true }
    stderr: StdioCollector { id: questionnaireFillErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.finalizeCorrectionError((questionnaireFillErr.text || questionnaireFillOut.text || "Échec de la correction du questionnaire.").slice(0, 500))
        return
      }
      root.finalizeQuestionnaireRun(questionnaireFillOut.text || "")
    }
  }

  function finalizeQuestionnaireRun(output) {
    var ctx = root._correctionRunContext
    if (!ctx) return
    var ev = CorrectionsStore.getEvaluation(root.corrections, ctx.classId)
    if (!ev) { root.finalizeCorrectionError("Évaluation introuvable."); return }
    var parsed = QuestionnairePromptBuilder.parseFilled(output, ev.questionnaireRows, ev.questionnaireColumns)
    var logTrim = String(parsed.log || "").trim()
    var vigilance = (logTrim !== "" && logTrim.toUpperCase() !== "RAS") ? logTrim : ""

    // Le log de cette copie = les arbitrages item par item + les points de
    // vigilance généraux. Les arbitrages y sont repris (en plus d'être
    // affichés sous leur ligne dans le popover) pour que "📄 Log" reste le
    // même point d'entrée que sur les deux autres pipelines, et pour que
    // le marqueur "à relire" se déclenche sur la bonne chose : ici, ce
    // n'est pas la lisibilité globale qui compte, ce sont les cas limites.
    var doubtLines = []
    ev.questionnaireRows.forEach(function(row, idx) {
      var d = String(parsed.doubts[String(idx)] || "").trim()
      if (!d) return
      doubtLines.push("- [" + (idx + 1) + "] " + QuestionnaireGrid.plainLabel(row.text) + " → " + d)
    })
    var parts = []
    if (parsed.missing.length > 0) {
      parts.push("- ⚠ Items non cochés par l'agent (comptés 0) : " + parsed.missing.join(", "))
    }
    if (doubtLines.length > 0) parts.push("## Arbitrages\n" + doubtLines.join("\n"))
    if (vigilance) parts.push("## Points de vigilance\n" + vigilance)
    var displayedLog = parts.join("\n\n")

    root.setCorrectionStudentPatch(ctx.classId, ctx.studentId, {
      status: "done",
      questionnaireChecks: parsed.checks,
      questionnaireAnswers: parsed.answers,
      questionnaireDoubts: parsed.doubts,
      log: displayedLog,
      needsReview: displayedLog !== "",
      error: "",
      reviewed: false,
      addendum: "",
      logItemStates: {},
      // Une recorrection repart du calcul automatique : garder une note
      // saisie à la main sur des cases qui viennent de changer en ferait
      // un chiffre sans rapport avec la grille affichée.
      noteSevere: "", noteBienveillante: ""
    })
    // Les demi-pages pèsent ~6 Mo par copie : les garder ferait grossir
    // ~/.local/state de 200 Mo par classe corrigée, et de nouveau à
    // chaque recorrection. Elles ne servent plus une fois la grille
    // remplie — prompt.txt, lui, reste, c'est ce qui permet de relire
    // après coup ce qui a été envoyé. Suppression bornée au dossier de
    // CE run et au seul motif *.png, qu'on vient d'y créer.
    questionnaireCleanupProc.command = [
      "timeout", "-k", "1", "15",
      "find", ctx.runDir, "-mindepth", "1", "-maxdepth", "1", "-type", "f", "-name", "*.png", "-delete"
    ]
    questionnaireCleanupProc.running = false
    questionnaireCleanupProc.running = true

    root._correctionRunContext = null
    root._questionnairePageImages = []
    root.correctionRunningStudentId = ""
    root.processCorrectionQueue()
  }

  // Nettoyage de confort : son échec n'a aucune conséquence sur la
  // correction, qui est déjà enregistrée à ce stade.
  Process { id: questionnaireCleanupProc }

  // Note toujours recalculée, jamais mise en cache — même raison que
  // competencyLiveNote() (Gabriel, 2026-09-27 : les notes stockées
  // finissaient systématiquement désynchronisées de la grille).
  function questionnaireComputed(studentId) {
    var ev = root.activeEvaluation()
    if (!ev || ev.pipeline !== "questionnaire" || !studentId) return null
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    return QuestionnaireGrid.computeNote(ev.questionnaireRows, entry.questionnaireChecks,
      (ev.questionnaireColumns || []).length, ev.questionnaireBareme)
  }

  // Ce qui est affiché/exporté : la correction manuelle si Gabriel en a
  // enregistré une, sinon le calcul. noteSevere est réutilisé comme
  // champ d'override, exactement comme dans le pipeline grille.
  // Avec la correction 1/3 temps : "16 / 20 → 16,5 / 20 (1/3 temps)".
  function questionnaireEffectiveNoteLabel(studentId) {
    var ev = root.activeEvaluation()
    if (!ev) return ""
    var info = root.questionnaireNoteInfo(ev, CorrectionsStore.studentEntry(ev, studentId))
    if (!info.baseLabel) return ""
    return info.applied ? (info.baseLabel + " → " + info.finalLabel + " (1/3 temps)") : info.baseLabel
  }

  // Un seul calcul pour l'écran, le PDF et le CSV — voir
  // QuestionnaireGrid.noteInfo(). Note brute (noteSevere si corrigée à la
  // main) → éventuelle marge 1/3 temps, toujours recalculée.
  function questionnaireNoteInfo(ev, entry) {
    return QuestionnaireGrid.noteInfo(ev.questionnaireRows, entry.questionnaireChecks,
      (ev.questionnaireColumns || []).length, ev.questionnaireBareme, entry.noteSevere, entry.tiersTemps)
  }

  // Bascule : la note finale est recalculée depuis la note brute à chaque
  // affichage, donc cliquer deux fois annule, et une recorrection ne
  // cumule jamais la marge.
  function toggleQuestionnaireTiersTemps(studentId) {
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!classId || !ev || !studentId) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    root.setCorrectionStudentPatch(classId, studentId, { tiersTemps: !entry.tiersTemps })
  }

  function saveQuestionnaireNote(studentId, note) {
    var classId = root.currentCorrectionsClassId()
    if (!classId || !studentId) return
    root.setCorrectionStudentPatch(classId, studentId, { noteSevere: String(note || "").trim() })
  }

  function resetQuestionnaireNoteOverride(studentId) {
    var classId = root.currentCorrectionsClassId()
    if (!classId || !studentId) return
    root.setCorrectionStudentPatch(classId, studentId, { noteSevere: "", noteBienveillante: "" })
  }

  // ---- popover "Grille" du pipeline questionnaire ------------------------

  property string questionnairePopoverStudentId: ""
  function openQuestionnairePopover(studentId) { root.questionnairePopoverStudentId = studentId }
  function closeQuestionnairePopover() { root.questionnairePopoverStudentId = "" }

  function questionnairePopoverEntry() {
    var ev = root.activeEvaluation()
    if (!ev || !root.questionnairePopoverStudentId) return CorrectionsStore.emptyStudentEntry()
    return CorrectionsStore.studentEntry(ev, root.questionnairePopoverStudentId)
  }

  function questionnairePopoverStudentLabel() {
    var cls = root.activeClass()
    var student = root.findStudentById(cls, root.questionnairePopoverStudentId)
    return student ? Store.studentLabel(student) : ""
  }

  function questionnaireTallyLabel(studentId) {
    var ev = root.activeEvaluation()
    if (!ev || ev.pipeline !== "questionnaire") return ""
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    var cols = ev.questionnaireColumns || []
    var t = QuestionnaireGrid.tally(ev.questionnaireRows, entry.questionnaireChecks, cols)
    var parts = cols.map(function(c, i) {
      return c + " : " + t.counts[i] + " × " + QuestionnaireGrid.columnPointsLabel(i, cols.length) + " pt"
    })
    if (t.missing > 0) parts.push("non coché : " + t.missing)
    return parts.join("   ·   ")
  }

  function questionnaireMissingCount(studentId) {
    var ev = root.activeEvaluation()
    if (!ev || ev.pipeline !== "questionnaire") return 0
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    return QuestionnaireGrid.tally(ev.questionnaireRows, entry.questionnaireChecks, ev.questionnaireColumns || []).missing
  }

  // Gabriel corrige une case à la main. Recliquer la case déjà cochée la
  // décoche : sur un questionnaire, "je ne tranche pas encore" est un
  // état utile (il veut rouvrir la copie), et c'est le seul moyen d'y
  // revenir une fois une case posée.
  function setQuestionnaireCheck(rowIndex, colIndex) {
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    var studentId = root.questionnairePopoverStudentId
    if (!ev || !classId || !studentId) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    var checks = {}
    for (var k in entry.questionnaireChecks) checks[k] = entry.questionnaireChecks[k]
    if (checks[String(rowIndex)] === colIndex) delete checks[String(rowIndex)]
    else checks[String(rowIndex)] = colIndex
    root.setCorrectionStudentPatch(classId, studentId, { questionnaireChecks: checks })
  }

  // ---- popover "Grille" : export PDF -------------------------------------
  // Même barre de saisie de chemin partagée que les autres exports (voir
  // confirmPathEntry) — le popover se ferme d'abord, c'est une modale
  // plein écran qui recouvrirait la barre.
  property bool questionnaireExportIncludeDetails: true
  property string _questionnaireExportStudentId: ""
  property string questionnairePdfExportError: ""
  property string questionnairePdfExportedPath: ""
  property string _pendingQuestionnairePdfPath: ""
  readonly property string questionnaireExportSrcPath: root.stateDir + "/.ghclasses-questionnaire-export.typ"
  // FileView.setText n'émet pas onSaved quand le contenu est identique —
  // sans ce garde-fou, réexporter deux fois la même grille ne
  // relancerait jamais la compilation (même correctif que
  // _competencyExportLastSrc).
  property string _questionnaireExportLastSrc: ""

  function requestExportQuestionnairePdf(studentId, includeDetails) {
    root._questionnaireExportStudentId = studentId
    root.questionnaireExportIncludeDetails = includeDetails
    root.closeQuestionnairePopover()
    var cls = root.activeClass()
    var student = root.findStudentById(cls, studentId)
    root.pathBarMode = "exportQuestionnairePdf"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/grille-" + root.slugify(student ? Store.studentLabel(student) : studentId) + "-" + ts + ".pdf"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function buildQuestionnaireTypst(studentId) {
    var ev = root.activeEvaluation()
    var cls = root.activeClass()
    if (!ev || ev.pipeline !== "questionnaire" || !cls) return ""
    var student = root.findStudentById(cls, studentId)
    if (!student) return ""
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    return QuestionnaireGrid.buildTypstSource(
      Store.studentLabel(student), cls.name, ev.title,
      ev.questionnaireColumns, ev.questionnaireRows,
      root.questionnaireTypstPayload(ev, entry, root.questionnaireExportIncludeDetails))
  }

  function questionnaireTypstPayload(ev, entry, includeAnswers) {
    var info = root.questionnaireNoteInfo(ev, entry)
    return {
      checks: entry.questionnaireChecks,
      answers: entry.questionnaireAnswers,
      doubts: entry.questionnaireDoubts,
      includeAnswers: includeAnswers,
      rawLabel: info.rawLabel,
      noteLabel: info.baseLabel,
      finalLabel: info.finalLabel,
      tiersTemps: info.applied,
      scaled: info.scaled
    }
  }

  // ---- export de classe : CSV des notes + PDF de toutes les grilles ------
  // (Gabriel, 2026-10-13) Même esprit que les exports de l'onglet Eval.
  // Compétences. Le PDF groupé n'embarque JAMAIS les lectures/arbitrages de
  // l'agent (includeAnswers: false) — Gabriel les imprime à la demande
  // depuis le popover "Grille" d'un élève.
  property string questionnaireCsvExportedPath: ""
  property string questionnaireClassPdfExportError: ""
  property string questionnaireClassPdfExportedPath: ""
  property string _pendingQuestionnaireClassPdfPath: ""
  property string _questionnaireClassExportLastSrc: ""
  readonly property string questionnaireClassExportSrcPath: root.stateDir + "/.ghclasses-questionnaire-class-export.typ"

  // Élèves dans l'ordre alphabétique, hors "retirés".
  function _questionnaireStudentsSorted() {
    var cls = root.activeClass()
    if (!cls) return []
    return cls.students.slice().sort(function(a, b) { return a.nom.localeCompare(b.nom) })
  }

  function buildQuestionnaireCsv() {
    var ev = root.activeEvaluation()
    var cls = root.activeClass()
    if (!ev || ev.pipeline !== "questionnaire" || !cls) return ""
    var maxItems = (ev.questionnaireRows || []).length
    var lines = ["Devoir;Classe;Élève;Points bruts (/" + maxItems + ");Note (/" + ev.questionnaireBareme
      + ");1/3 temps;Note finale (/" + ev.questionnaireBareme + ")"]
    root._questionnaireStudentsSorted().forEach(function(s) {
      var entry = CorrectionsStore.studentEntry(ev, s.id)
      var fields = [ev.title, cls.name, Store.studentLabel(s)]
      if (entry.excluded) {
        fields.push("ABS", "ABS", "", "ABS")
        lines.push(fields.map(function(f) { return Draw.csvField(f) }).join(";"))
        return
      }
      if (entry.status === "done") {
        var info = root.questionnaireNoteInfo(ev, entry)
        fields.push(QuestionnaireGrid.formatNote(info.computed.raw), info.baseValue, info.applied ? "oui" : "", info.finalValue)
      } else {
        fields.push("", "", "", "")
      }
      lines.push(fields.map(function(f) { return Draw.csvField(f) }).join(";"))
    })
    return lines.join("\n") + "\n"
  }

  function exportQuestionnaireCsv() {
    var cls = root.activeClass()
    var ev = root.activeEvaluation()
    if (!cls || !ev) return
    root.pathBarMode = "exportQuestionnaireCsv"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/notes-" + root.slugify(cls.name) + "-" + root.slugify(ev.title) + "-" + ts + ".csv"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function startQuestionnaireCsvExport(destPath) {
    root.questionnaireCsvExportedPath = ""
    questionnaireCsvExportFile.path = destPath
    var csv = root.buildQuestionnaireCsv()
    Qt.callLater(function() { questionnaireCsvExportFile.setText(csv) })
  }

  FileView {
    id: questionnaireCsvExportFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root.questionnaireCsvExportedPath = questionnaireCsvExportFile.path
  }

  function buildQuestionnaireClassTypst() {
    var ev = root.activeEvaluation()
    var cls = root.activeClass()
    if (!ev || ev.pipeline !== "questionnaire" || !cls) return ""
    var entries = []
    root._questionnaireStudentsSorted().forEach(function(s) {
      var entry = CorrectionsStore.studentEntry(ev, s.id)
      if (entry.excluded || entry.status !== "done") return
      entries.push({ studentLabel: Store.studentLabel(s), payload: root.questionnaireTypstPayload(ev, entry, false) })
    })
    if (!entries.length) return ""
    return QuestionnaireGrid.buildClassTypst(cls.name, ev.title, ev.questionnaireColumns, ev.questionnaireRows, entries)
  }

  function exportQuestionnaireClassPdf() {
    var cls = root.activeClass()
    var ev = root.activeEvaluation()
    if (!cls || !ev) return
    root.pathBarMode = "exportQuestionnaireClassPdf"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/grilles-" + root.slugify(cls.name) + "-" + root.slugify(ev.title) + "-" + ts + ".pdf"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function startQuestionnaireClassPdfExport(destPath) {
    var src = root.buildQuestionnaireClassTypst()
    root.questionnaireClassPdfExportError = ""
    root.questionnaireClassPdfExportedPath = ""
    if (!src) { root.questionnaireClassPdfExportError = "Aucune copie corrigée à exporter."; return }
    root._pendingQuestionnaireClassPdfPath = destPath
    // Même garde-fou que _questionnaireExportLastSrc : setText n'émet pas
    // onSaved si le contenu est identique.
    if (src === root._questionnaireClassExportLastSrc) {
      root._startQuestionnaireClassPdfCompile()
    } else {
      root._questionnaireClassExportLastSrc = src
      questionnaireClassExportSrcFile.setText(src)
    }
  }

  function _startQuestionnaireClassPdfCompile() {
    questionnaireClassPdfCompileProc.command = ["typst", "compile", root.questionnaireClassExportSrcPath, root._pendingQuestionnaireClassPdfPath]
    questionnaireClassPdfCompileProc.running = false
    questionnaireClassPdfCompileProc.running = true
  }

  FileView {
    id: questionnaireClassExportSrcFile
    path: root.questionnaireClassExportSrcPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startQuestionnaireClassPdfCompile()
  }

  Process {
    id: questionnaireClassPdfCompileProc
    stderr: StdioCollector { id: questionnaireClassPdfCompileErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.questionnaireClassPdfExportError = (questionnaireClassPdfCompileErr.text || "Échec de l'export PDF.").slice(0, 500)
        return
      }
      root.questionnaireClassPdfExportedPath = root._pendingQuestionnaireClassPdfPath
    }
  }

  // ---- export de classe, évaluations par grille de compétences -----------
  // (Gabriel, 2026-10-21, fin de la correction du commentaire guidé de la
  // 2nde B) Même esprit que les exports de l'onglet Eval. Compétences : un
  // CSV des notes et un PDF unique, une fiche par page. Le PDF n'embarque
  // jamais les commentaires par critère de l'agent (comme l'export
  // individuel par défaut). Seules les copies "corrigées" sont imprimées.
  property string competencyCsvExportedPath: ""
  property string competencyClassPdfExportError: ""
  property string competencyClassPdfExportedPath: ""
  property string _pendingCompetencyClassPdfPath: ""
  property string _competencyClassExportLastSrc: ""
  readonly property string competencyClassExportSrcPath: root.stateDir + "/.ghclasses-competency-class-export.typ"

  function evaluationIsCompetency() {
    var ev = root.activeEvaluation()
    return !!(ev && ev.pipeline !== "questionnaire" && ev.gridId && CompetencyGrids.findGrid(ev.gridId))
  }

  // Note shown/exported for a student: Gabriel's hand-typed override if any,
  // else the live calculation — same as the individual PDF.
  function _competencyNoteOf(ev, grid, entry) {
    if (entry.noteSevere !== "" || entry.noteBienveillante !== "") return entry.noteSevere
    return root._gridNote(grid, entry.competencyChecks, ev.criteriaWeights).severe
  }

  // Automatic note of a grid; a hybrid copy has none until every row —
  // the teacher's too — is ticked ("à compléter").
  function _gridNote(grid, checks, weights) {
    if (grid && grid.hybrid && !CompetencyGrids.isGridComplete(grid, checks)) return { severe: "", bienveillante: "" }
    return CompetencyGrids.computeWeightedNote(grid, checks, weights)
  }

  function buildCompetencyClassCsv() {
    var ev = root.activeEvaluation()
    var cls = root.activeClass()
    if (!ev || !cls || !root.evaluationIsCompetency()) return ""
    var grid = CompetencyGrids.findGrid(ev.gridId)
    var lines = ["Devoir;Classe;Élève;Note;1/3 temps"]
    root._questionnaireStudentsSorted().forEach(function(s) {
      var entry = CorrectionsStore.studentEntry(ev, s.id)
      var note = entry.excluded ? "ABS" : (entry.status === "done" ? root._competencyNoteOf(ev, grid, entry) : "")
      lines.push([ev.title, cls.name, Store.studentLabel(s), note, (!entry.excluded && entry.tiersTemps) ? "oui" : ""].map(function(f) { return Draw.csvField(f) }).join(";"))
    })
    return lines.join("\n") + "\n"
  }

  function exportCompetencyCsv() {
    var cls = root.activeClass()
    var ev = root.activeEvaluation()
    if (!cls || !ev) return
    root.pathBarMode = "exportCompetencyCsv"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/notes-" + root.slugify(cls.name) + "-" + root.slugify(ev.title) + "-" + ts + ".csv"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function startCompetencyCsvExport(destPath) {
    root.competencyCsvExportedPath = ""
    competencyCsvExportFile.path = destPath
    var csv = root.buildCompetencyClassCsv()
    Qt.callLater(function() { competencyCsvExportFile.setText(csv) })
  }

  FileView {
    id: competencyCsvExportFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root.competencyCsvExportedPath = competencyCsvExportFile.path
  }

  function buildCompetencyClassTypst() {
    var ev = root.activeEvaluation()
    var cls = root.activeClass()
    if (!ev || !cls || !root.evaluationIsCompetency()) return ""
    var grid = CompetencyGrids.findGrid(ev.gridId)
    var bullets = root.evaluationUsesBullets(ev)
    var entries = []
    root._questionnaireStudentsSorted().forEach(function(s) {
      var entry = CorrectionsStore.studentEntry(ev, s.id)
      if (entry.excluded || entry.status !== "done") return
      entries.push({ studentLabel: Store.studentLabel(s), payload: {
        checks: entry.competencyChecks,
        appreciation: (bullets && !entry.pdfShowAppreciation) ? "" : entry.appreciation,
        note: root._competencyNoteOf(ev, grid, entry) || "",
        justifications: entry.competencyJustifications,
        includeJustifications: false,
        inlineNote: true,
        comments: bullets ? (entry.pdfShowComments ? entry.commentBullets : []) : [],
        bulletsMode: bullets,
        plan: ((grid.hybrid || grid.hasPlan) && entry.pdfShowPlan) ? entry.plan : ""
      } })
    })
    if (!entries.length) return ""
    return CompetencyGrids.buildClassEvaluationTypst(cls.name, grid, ev.title, undefined, entries)
  }

  function exportCompetencyClassPdf() {
    var cls = root.activeClass()
    var ev = root.activeEvaluation()
    if (!cls || !ev) return
    root.pathBarMode = "exportCompetencyClassPdf"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/grilles-" + root.slugify(cls.name) + "-" + root.slugify(ev.title) + "-" + ts + ".pdf"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function startCompetencyClassPdfExport(destPath) {
    var src = root.buildCompetencyClassTypst()
    root.competencyClassPdfExportError = ""
    root.competencyClassPdfExportedPath = ""
    if (!src) { root.competencyClassPdfExportError = "Aucune copie corrigée à exporter."; return }
    root._pendingCompetencyClassPdfPath = destPath
    // Même garde-fou que les autres exports : setText n'émet pas onSaved si
    // le contenu est identique.
    if (src === root._competencyClassExportLastSrc) {
      root._startCompetencyClassPdfCompile()
    } else {
      root._competencyClassExportLastSrc = src
      competencyClassExportSrcFile.setText(src)
    }
  }

  function _startCompetencyClassPdfCompile() {
    competencyClassPdfCompileProc.command = ["typst", "compile", root.competencyClassExportSrcPath, root._pendingCompetencyClassPdfPath]
    competencyClassPdfCompileProc.running = false
    competencyClassPdfCompileProc.running = true
  }

  FileView {
    id: competencyClassExportSrcFile
    path: root.competencyClassExportSrcPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startCompetencyClassPdfCompile()
  }

  Process {
    id: competencyClassPdfCompileProc
    stderr: StdioCollector { id: competencyClassPdfCompileErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.competencyClassPdfExportError = (competencyClassPdfCompileErr.text || "Échec de l'export PDF.").slice(0, 500)
        return
      }
      root.competencyClassPdfExportedPath = root._pendingCompetencyClassPdfPath
    }
  }

  // ---- rapport de correction (Gabriel, 2026-10-21) -----------------------
  // On demand only (button), once the class is corrected: per criterion the
  // palier counts (computed here) + a synthesis of the recurring faults, one
  // text-only agent call per criterion, run one after the other. Anonymous.
  // See lib/ClassReport.js. The syntheses are kept in memory until the PDF
  // is saved, so a cancelled/failed save does not cost new agent calls.
  property bool reportRunning: false
  property string reportProgress: ""
  property string reportError: ""
  property string reportPdfExportedPath: ""
  property var _reportCtx: null
  property bool _reportRetried: false
  property string _reportMode: "full"   // "full" | "student" (version élèves / familles)
  property var _studentSections: []
  property var _reportEntries: []
  property var _reportQueue: []
  property var _reportSections: []
  property int _reportTotal: 0
  property string _pendingReportPdfPath: ""
  property string _reportExportLastSrc: ""
  readonly property string reportExportSrcPath: root.stateDir + "/.ghclasses-report-export.typ"
  // Syntheses of the full report, kept on disk per class (Gabriel,
  // 2026-10-21) so the student digest never re-runs the criteria after a
  // shell restart: { "<classId>": { sig, evaluationTitle, sections } }.
  readonly property string reportCachePath: root.stateDir + "/report-syntheses.json"
  FileView {
    id: reportCacheFile
    path: root.reportCachePath
    watchChanges: false
    atomicWrites: true
    printErrors: false
  }

  function _readReportCache() {
    try { return JSON.parse(reportCacheFile.text() || "{}") } catch (e) { return {} }
  }

  function _saveReportCache() {
    var c = root._reportCtx
    if (!c || root._reportSections.length === 0) return
    var all = root._readReportCache()
    all[c.classId] = { sig: c.sig, evaluationTitle: c.evaluationTitle, sections: root._reportSections }
    reportCacheFile.setText(JSON.stringify(all))
  }

  function startCompetencyReport(mode) {
    if (root.reportRunning || !root.evaluationIsCompetency()) return
    root._reportMode = mode === "student" ? "student" : "full"
    var ev = root.activeEvaluation()
    var cls = root.activeClass()
    var grid = CompetencyGrids.findGrid(ev.gridId)
    var entries = []
    root._questionnaireStudentsSorted().forEach(function(s) {
      var entry = CorrectionsStore.studentEntry(ev, s.id)
      if (entry.excluded || entry.status !== "done") return
      entries.push({ checks: entry.competencyChecks, justifications: entry.competencyJustifications, note: root._competencyNoteOf(ev, grid, entry) })
    })
    root.reportError = ""
    root.reportPdfExportedPath = ""
    if (entries.length === 0) { root.reportError = "Aucune copie corrigée : rien à synthétiser."; return }
    var stats = ClassReport.computeStats(grid, entries)
    // The student digest is derived from the full report's syntheses: when
    // they are still in memory and the class's palier counts have not moved,
    // reuse them instead of re-running every criterion.
    var sig = JSON.stringify(stats.rows.map(function(r) { return r.counts }))
    var classId = root.currentCorrectionsClassId()
    var cached = false
    if (root._reportMode === "student") {
      var onDisk = root._readReportCache()[classId]
      if (onDisk && onDisk.sig === sig && onDisk.evaluationTitle === ev.title && (onDisk.sections || []).length > 0) {
        root._reportSections = onDisk.sections
        cached = true
      }
    }
    root._reportCtx = { className: cls.name, evaluationTitle: ev.title, gridName: grid.name, baremeTotal: ev.baremeTotal, stats: stats, sig: sig, classId: classId }
    if (root._reportMode === "student" && cached) { root._startStudentSummary(); return }
    root._reportEntries = entries
    root._reportQueue = stats.rows.slice()
    root._reportSections = []
    root._reportTotal = stats.rows.length
    root.reportRunning = true
    root._reportNext()
  }

  function _reportNext() {
    if (!root.reportRunning) return
    while (root._reportQueue.length > 0) {
      var row = root._reportQueue[0]
      var items = ClassReport.collectItems(row.idx, root._reportEntries)
      root.reportProgress = "Rapport : critère " + (root._reportTotal - root._reportQueue.length + 1) + "/" + root._reportTotal + "…"
      if (items.length === 0) {
        // Everyone at "Maîtrisé" (or no remark at all): nothing to synthesize.
        root._reportSections = root._reportSections.concat([{ text: row.text, counts: row.counts, total: row.total,
          synthese: row.total > 0 && row.counts[3] === row.total ? "Critère maîtrisé par l'ensemble de la classe." : "", fautes: [] }])
        root._reportQueue = root._reportQueue.slice(1)
        continue
      }
      var c = root._reportCtx
      var prompt = ClassReport.buildCriterionPrompt({ evaluationTitle: c.evaluationTitle, className: c.className, gridName: c.gridName,
        criterionText: row.text, counts: row.counts, items: items })
      reportCriterionProc.command = ClaudeRunner.buildCommand(prompt, { model: "sonnet", effort: "low" })
      reportCriterionProc.running = false
      reportCriterionProc.running = true
      return
    }
    root._reportFinish()
  }

  Process {
    id: reportCriterionProc
    stdout: StdioCollector { id: reportCriterionOut; waitForEnd: true }
    stderr: StdioCollector { id: reportCriterionErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (!root.reportRunning || root._reportQueue.length === 0) return   // cancelled meanwhile
      var row = root._reportQueue[0]
      var parsed = exitCode === 0 ? ClassReport.parseCriterion(reportCriterionOut.text || "") : { synthese: "", fautes: [] }
      // One retry per criterion (a transient "Overloaded" must not leave a hole
      // in the report); the second failure is reported in the PDF itself.
      if (parsed.synthese === "" && !root._reportRetried) {
        root._reportRetried = true
        reportCriterionProc.running = false
        reportCriterionProc.running = true
        return
      }
      root._reportRetried = false
      if (parsed.synthese === "") parsed.synthese = "(Synthèse indisponible pour ce critère : l'appel a échoué.)"
      root._reportSections = root._reportSections.concat([{ text: row.text, counts: row.counts, total: row.total, synthese: parsed.synthese, fautes: parsed.fautes }])
      root._reportQueue = root._reportQueue.slice(1)
      root._reportNext()
    }
  }

  function cancelCompetencyReport() {
    root._reportRetried = false
    reportCriterionProc.running = false
    studentSummaryProc.running = false
    root.reportRunning = false
    root.reportProgress = ""
    root._reportQueue = []
  }

  function _reportFinish() {
    root._saveReportCache()
    if (root._reportMode === "student") { root._startStudentSummary(); return }
    root.reportRunning = false
    root.reportProgress = ""
    var cls = root.activeClass()
    var ev = root.activeEvaluation()
    root.pathBarMode = "exportCompetencyReportPdf"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/rapport-" + root.slugify(cls ? cls.name : "classe") + "-" + root.slugify(ev ? ev.title : "devoir") + "-" + ts + ".pdf"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  // Version élèves / familles (Gabriel, 2026-10-21): every criterion in the
  // grid's order, the code does the counting, ONE text-only call writes the
  // sentences from the full report's syntheses.
  function _startStudentSummary() {
    var c = root._reportCtx
    root.reportRunning = true
    root.reportProgress = "Version élèves / familles : rédaction…"
    var prompt = ClassReport.buildStudentSummaryPrompt({ evaluationTitle: c.evaluationTitle, className: c.className, sections: root._reportSections })
    studentSummaryProc.command = ClaudeRunner.buildCommand(prompt, { model: "sonnet", effort: "low" })
    studentSummaryProc.running = false
    studentSummaryProc.running = true
  }

  Process {
    id: studentSummaryProc
    stdout: StdioCollector { id: studentSummaryOut; waitForEnd: true }
    stderr: StdioCollector { id: studentSummaryErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (!root.reportRunning) return   // cancelled meanwhile
      var parsed = exitCode === 0 ? ClassReport.parseStudentSummary(studentSummaryOut.text || "") : { byNumber: {} }
      // An agent failure still yields a usable page: the first sentence of
      // each criterion's own synthesis stands in for a missing sentence.
      root._studentSections = root._reportSections.map(function(sec, i) {
        return { text: sec.text, counts: sec.counts, total: sec.total, sentence: parsed.byNumber[i + 1] || ClassReport.firstSentence(sec.synthese) }
      })
      root.reportRunning = false
      root.reportProgress = ""
      var cls = root.activeClass()
      var ev = root.activeEvaluation()
      root.pathBarMode = "exportStudentReportPdf"
      var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
      pathBarField.text = root.homeDir + "/Downloads/bilan-eleves-" + root.slugify(cls ? cls.name : "classe") + "-" + root.slugify(ev ? ev.title : "devoir") + "-" + ts + ".pdf"
      Qt.callLater(function() { pathBarField.forceActiveFocus() })
    }
  }

  function startStudentReportPdfExport(destPath) {
    var c = root._reportCtx
    root.reportError = ""
    root.reportPdfExportedPath = ""
    if (!c || root._studentSections.length === 0) { root.reportError = "Aucun bilan à enregistrer : relance-le."; return }
    var src = ClassReport.buildStudentReportTypst({ className: c.className, evaluationTitle: c.evaluationTitle,
      baremeTotal: c.baremeTotal, stats: c.stats, sections: root._studentSections })
    root._writeReportSourceAndCompile(src, destPath)
  }

  function _writeReportSourceAndCompile(src, destPath) {
    root._pendingReportPdfPath = destPath
    if (src === root._reportExportLastSrc) {
      root._startReportPdfCompile()
    } else {
      root._reportExportLastSrc = src
      reportExportSrcFile.setText(src)
    }
  }

  function startCompetencyReportPdfExport(destPath) {
    var c = root._reportCtx
    root.reportError = ""
    root.reportPdfExportedPath = ""
    if (!c || root._reportSections.length === 0) { root.reportError = "Aucun rapport à enregistrer : relance-le."; return }
    var src = ClassReport.buildReportTypst({ className: c.className, evaluationTitle: c.evaluationTitle, gridName: c.gridName,
      baremeTotal: c.baremeTotal, stats: c.stats, sections: root._reportSections })
    root._writeReportSourceAndCompile(src, destPath)
  }

  function _startReportPdfCompile() {
    reportPdfCompileProc.command = ["typst", "compile", root.reportExportSrcPath, root._pendingReportPdfPath]
    reportPdfCompileProc.running = false
    reportPdfCompileProc.running = true
  }

  FileView {
    id: reportExportSrcFile
    path: root.reportExportSrcPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startReportPdfCompile()
  }

  Process {
    id: reportPdfCompileProc
    stderr: StdioCollector { id: reportPdfCompileErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.reportError = (reportPdfCompileErr.text || "Échec de l'export du rapport.").slice(0, 500)
        return
      }
      root.reportPdfExportedPath = root._pendingReportPdfPath
    }
  }

  function startQuestionnairePdfExport(destPath) {
    var src = root.buildQuestionnaireTypst(root._questionnaireExportStudentId)
    if (!src) return
    root.questionnairePdfExportError = ""
    root.questionnairePdfExportedPath = ""
    root._pendingQuestionnairePdfPath = destPath
    if (src === root._questionnaireExportLastSrc) {
      root._startQuestionnairePdfCompile()
    } else {
      root._questionnaireExportLastSrc = src
      questionnaireExportSrcFile.setText(src)
    }
  }

  function _startQuestionnairePdfCompile() {
    questionnairePdfCompileProc.command = ["typst", "compile", root.questionnaireExportSrcPath, root._pendingQuestionnairePdfPath]
    questionnairePdfCompileProc.running = false
    questionnairePdfCompileProc.running = true
  }

  FileView {
    id: questionnaireExportSrcFile
    path: root.questionnaireExportSrcPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startQuestionnairePdfCompile()
  }

  Process {
    id: questionnairePdfCompileProc
    stderr: StdioCollector { id: questionnairePdfCompileErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.questionnairePdfExportError = (questionnairePdfCompileErr.text || "Échec de l'export PDF.").slice(0, 500)
        return
      }
      root.questionnairePdfExportedPath = root._pendingQuestionnairePdfPath
    }
  }

  // ---- grid-first pipeline (Gabriel, 2026-09-27) -------------------------
  //
  // Two chained headless calls, reusing the SAME queue/mkdir/anonymize
  // context as the older single-shot pipeline above (branched at
  // correctionAnonymizeCopyProc.onExited): (1) read the copy and fill the
  // évaluation's competency grid — read-only (ClaudeRunner.buildCheckCommand,
  // same --allowedTools Read mechanism already used by "Vérifier les
  // fichiers" below), answers captured on stdout, nothing written to disk;
  // (2) generate the appreciation FROM that filled grid, reusing
  // PromptBuilder.buildEvalAppreciationPrompt verbatim — the Eval.
  // Compétences tab's own, already-validated prompt. The note itself is
  // NOT a third agent call — see CompetencyGrids.computeWeightedNote(), a
  // plain deterministic calculation from the grid + Gabriel's own weights,
  // computed synchronously wherever it's needed instead. See
  // [[gh-corrections-plugin]] for why the fill/write split tested more
  // reliably than the older single-shot prompt.
  property var _competencyGrid: null
  property var _competencyChecks: ({})
  property var _competencyJustifications: ({})
  property string _competencyLog: ""
  property string _competencyAppreciation: ""
  // true when startCompetencyAppreciation() was triggered by "Régénérer
  // l'appréciation" rather than a full grid-fill run — the finalize step
  // then leaves the note (and the grid/log) untouched, only overwriting
  // appreciation. See Gabriel, 2026-09-27: he wants the two regenerations
  // fully independent (agreeing with the note but not the appreciation,
  // or vice versa, must be possible).
  property bool _competencyAppreciationOnly: false
  // Which regeneration is running, for the popover's button labels.
  property string competencyRegenKind: ""
  // One-shot free text Gabriel can attach before regenerating the
  // appreciation only (ex. "l'axe II, bien que complet, est bâclé") —
  // reuses StudentCorrection.addendum, same one-shot/consumed-after-use
  // semantics as the older pipeline's addendum. Empty for a full run.
  property string _competencyAddendum: ""
  // "courte"/"moyenne"/"longue" — picked via the dropdown next to
  // "Régénérer l'appréciation" (Gabriel, 2026-09-28); "moyenne" for a full
  // grid-fill run (no UI for it there yet, and it reproduces the original
  // fixed wording unchanged).
  property string _competencyAppreciationLength: "moyenne"

  function startCompetencyGridFill() {
    root.competencyRegenKind = ""
    var ctx = root._correctionRunContext
    if (!ctx) return
    var ev = CorrectionsStore.getEvaluation(root.corrections, ctx.classId)
    if (!ev) { root.finalizeCorrectionError("Évaluation introuvable."); return }
    var grid = CompetencyGrids.findGrid(ev.gridId)
    if (!grid) { root.finalizeCorrectionError("Grille de compétences introuvable pour cette évaluation."); return }

    var isWritingException = ev.writingExceptions.indexOf(ctx.studentId) !== -1
    var writingMode = isWritingException
      ? (ev.writingMode === "manuscrit" ? "tapuscrit" : "manuscrit")
      : ev.writingMode

    root._competencyGrid = grid
    root._competencyAppreciationOnly = false
    root._competencyAddendum = ""
    root._competencyAppreciationLength = "moyenne"
    root._competencyBullets = null
    root._competencyConclusion = ""
    root._competencyDoubts = ({})
    root._competencyPlan = ""
    root._competencyMaxBullets = CommentGuidePromptBuilder.DEFAULT_MAX_BULLETS
    var studentEntry = CorrectionsStore.studentEntry(ev, ctx.studentId)
    var prompt = CompetencyPromptBuilder.buildFillGridPrompt({
      guided: !!grid.bullets, hybrid: !!grid.hybrid, extractPlan: !!(grid.hybrid || grid.hasPlan), tiersTemps: !!studentEntry.tiersTempsAmenage,
      copyPath: ctx.anonymizedCopyPath,
      writingMode: writingMode,
      sujetPath: ev.sujetPath, corrigePath: ev.corrigePath,
      niveauClasse: ev.niveauClasse, guideMode: ev.guideMode, bienveillance: ev.bienveillance, complements: ev.complements,
      gridRubricText: CompetencyGrids.buildGridRubricText(grid),
      // Hybrid grid: the agent only sees (and is told about) its own rows.
      rows: grid.hybrid ? grid.rows.filter(function(r) { return r.owner !== "teacher" }) : grid.rows
    })
    competencyFillProc.command = ClaudeRunner.buildCheckCommand(prompt, root.correctionRunAgentOpts())
    competencyFillProc.running = false
    competencyFillProc.running = true
  }

  Process {
    id: competencyFillProc
    stdout: StdioCollector { id: competencyFillOut; waitForEnd: true }
    stderr: StdioCollector { id: competencyFillErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.finalizeCorrectionError((competencyFillErr.text || competencyFillOut.text || "Échec du remplissage de la grille.").slice(0, 500))
        return
      }
      var parsed = CompetencyPromptBuilder.parseFilledGrid(competencyFillOut.text || "", root._competencyGrid.rows)
      root._competencyChecks = parsed.checks
      root._competencyJustifications = parsed.justifications
      root._competencyLog = parsed.log
      root._competencyConclusion = parsed.conclusion || ""
      root._competencyDoubts = parsed.doubts || {}
      root._competencyPlan = parsed.plan || ""
      root.startCompetencyAppreciation()
    }
  }

  // "Commentaire guidé" grids (grid.bullets): step 2 writes bullet comments
  // (from the Eval. Compétences bank + new ones) and a short commentaire
  // personnel instead of the 3-paragraph appreciation — see
  // CommentGuidePromptBuilder.js. null = this run produces no bullets.
  property var _competencyBullets: null
  property string _competencyConclusion: ""
  property var _competencyDoubts: ({})
  property string _competencyPlan: "" // hybrid grids: the student's plan as extracted by the agent
  property int _competencyMaxBullets: 0

  // Since 2026-10-27 (Gabriel) no appréciation is ever generated by the
  // agent: the field is written by hand, and a (re-)correction leaves it
  // alone. Only the "Commentaire guidé" bullets start empty, so a
  // re-correction never keeps the tasks of a previous reading of the copy.
  function startCompetencyAppreciation() {
    var grid = root._competencyGrid
    if (!grid) { root.finalizeCorrectionError("Grille perdue en cours de correction."); return }
    root._competencyBullets = grid.bullets ? [] : null
    root.finalizeCompetencyFullRun()
  }

  function startCommentBullets() {
    var grid = root._competencyGrid
    var prompt = CommentGuidePromptBuilder.buildBulletsPrompt({
      gridName: grid.name, rows: grid.rows,
      checks: root._competencyChecks, justifications: root._competencyJustifications,
      maxBullets: root._competencyMaxBullets, categories: grid.categories,
      conclusionLine: root._competencyConclusion, addendum: root._competencyAddendum
    })
    competencyBulletsProc.command = ClaudeRunner.buildCommand(prompt, root.correctionRunAgentOpts())
    competencyBulletsProc.running = false
    competencyBulletsProc.running = true
  }

  Process {
    id: competencyBulletsProc
    stdout: StdioCollector { id: competencyBulletsOut; waitForEnd: true }
    stderr: StdioCollector { id: competencyBulletsErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.finalizeCorrectionError((competencyBulletsErr.text || "Échec de la génération des commentaires.").slice(0, 500))
        return
      }
      var parsed = CommentGuidePromptBuilder.parseBullets(competencyBulletsOut.text || "", root._competencyMaxBullets, root._competencyGrid.categories)
      root._competencyBullets = parsed.bullets
      // Commentaire guidé: the appréciation is now the summary of the
      // per-critère comments (Gabriel, 2026-10-19), written by its own
      // button — regenerating only the bullets must leave it untouched; a
      // full re-correction starts it over empty (never leave a stale summary
      // of a previous reading of the copy).
      // (A QML string property can't hold undefined — "leave it untouched"
      // is expressed by finalizeCompetencyAppreciationOnly's argument.)
      if (root._competencyAppreciationOnly) root.finalizeCompetencyAppreciationOnly(true)
      else { root._competencyAppreciation = ""; root.finalizeCompetencyFullRun() }
    }
  }

  // The note is NEVER cached at correction time (Gabriel, 2026-09-27, after
  // finding most displayed notes stale/inconsistent with the grid): it's
  // free, instant arithmetic, so caching it only creates a staleness bug —
  // see competencyLiveNote()/competencyEffectiveNote() below, computed
  // fresh every time from whatever the grid + weights currently are.
  // noteSevere/noteBienveillante on a StudentCorrection now mean ONLY "a
  // grade Gabriel typed by hand to override the automatic one" — "" means
  // no override, follow the live calculation.
  function finalizeCompetencyFullRun() {
    var ctx = root._correctionRunContext
    if (!ctx) return
    var logTrim = String(root._competencyLog || "").trim()
    var needsReview = logTrim !== "" && logTrim.toUpperCase() !== "RAS"
    root.setCorrectionStudentPatch(ctx.classId, ctx.studentId, {
      status: "done",
      competencyChecks: root._competencyChecks,
      competencyJustifications: root._competencyJustifications,
      commentBullets: root._competencyBullets !== null ? root._competencyBullets : undefined,
      conclusionNote: root._competencyBullets !== null ? root._competencyConclusion : undefined,
      competencyDoubts: root._competencyDoubts,
      plan: (root._competencyGrid && (root._competencyGrid.hybrid || root._competencyGrid.hasPlan)) ? root._competencyPlan : undefined,
      log: needsReview ? logTrim : "",
      needsReview: needsReview,
      error: "",
      reviewed: false,
      logItemStates: {}
    })
    root._correctionRunContext = null
    root._competencyGrid = null
    root.correctionRunningStudentId = ""
    root.processCorrectionQueue()
  }

  // Companion to finalizeCompetencyFullRun() for "Régénérer l'appréciation"
  // alone — touches appreciation (and consumes the one-shot addendum) only,
  // the grid/log/note are left exactly as they were.
  function finalizeCompetencyAppreciationOnly(keepAppreciation) {
    var ctx = root._correctionRunContext
    if (!ctx) return
    root.setCorrectionStudentPatch(ctx.classId, ctx.studentId, {
      status: "done",
      appreciation: keepAppreciation ? undefined : root._competencyAppreciation,
      commentBullets: root._competencyBullets !== null ? root._competencyBullets : undefined,
      addendum: ""
    })
    root._correctionRunContext = null
    root._competencyGrid = null
    root._competencyAppreciationOnly = false
    root.correctionRunningStudentId = ""
    root.processCorrectionQueue()
  }

  // Always-fresh automatic note for a student — pure calculation from the
  // grid's current checks and the évaluation's current weights, never
  // stored, so it can never go stale.
  function competencyLiveNote(studentId) {
    var ev = root.activeEvaluation()
    if (!ev || !ev.gridId || !studentId) return { severe: "", bienveillante: "" }
    var grid = CompetencyGrids.findGrid(ev.gridId)
    if (!grid) return { severe: "", bienveillante: "" }
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    return root._gridNote(grid, entry.competencyChecks, ev.criteriaWeights)
  }

  // What's actually shown/exported for a student: Gabriel's hand-typed
  // override if he's saved one, otherwise the live automatic calculation.
  function competencyEffectiveNote(studentId) {
    var ev = root.activeEvaluation()
    var entry = ev ? CorrectionsStore.studentEntry(ev, studentId) : CorrectionsStore.emptyStudentEntry()
    if (entry.noteSevere !== "" || entry.noteBienveillante !== "") {
      return { severe: entry.noteSevere, bienveillante: entry.noteBienveillante }
    }
    return root.competencyLiveNote(studentId)
  }

  // Clears a hand-typed override, going back to the automatic calculation.
  function resetCompetencyNoteOverride(studentId) {
    var classId = root.currentCorrectionsClassId()
    if (!classId || !studentId) return
    root.setCorrectionStudentPatch(classId, studentId, { noteSevere: "", noteBienveillante: "" })
  }

  // ---- Compétences popover ------------------------------------------------

  property string competencyGridPopoverStudentId: ""
  function openCompetencyGridPopover(studentId) { root.competencyGridPopoverStudentId = studentId }
  function closeCompetencyGridPopover() { root.competencyGridPopoverStudentId = "" }

  function competencyGridPopoverGrid() {
    var ev = root.activeEvaluation()
    return (ev && ev.gridId) ? CompetencyGrids.findGrid(ev.gridId) : null
  }

  function competencyGridPopoverEntry() {
    var ev = root.activeEvaluation()
    if (!ev || !root.competencyGridPopoverStudentId) return CorrectionsStore.emptyStudentEntry()
    return CorrectionsStore.studentEntry(ev, root.competencyGridPopoverStudentId)
  }

  function competencyGridPopoverStudentLabel() {
    var cls = root.activeClass()
    if (!cls) return ""
    for (var i = 0; i < cls.students.length; i++) {
      if (cls.students[i].id === root.competencyGridPopoverStudentId) return Store.studentLabel(cls.students[i])
    }
    return ""
  }

  // Gabriel overriding one cell by hand — takes effect immediately, no
  // re-run needed; he adjusts the appreciation text himself afterward if
  // the change is significant enough to warrant it (see Gabriel,
  // 2026-09-27: appreciation stays a plain editable field either way).
  function setCompetencyCheck(rowIndex, colIndex) {
    var classId = root.currentCorrectionsClassId()
    if (!classId || !root.competencyGridPopoverStudentId) return
    var entry = root.competencyGridPopoverEntry()
    var checks = {}
    for (var k in entry.competencyChecks) checks[k] = entry.competencyChecks[k]
    checks[String(rowIndex)] = colIndex
    // Picking a cell by hand settles the agent's hesitation on that row.
    var doubts = {}
    for (var d in entry.competencyDoubts) if (d !== String(rowIndex)) doubts[d] = true
    root.setCorrectionStudentPatch(classId, root.competencyGridPopoverStudentId, { competencyChecks: checks, competencyDoubts: doubts })
  }

  // ---- weights popover (creation AND on an existing évaluation) ----------
  //
  // Gabriel, 2026-09-27: rebalancing must be possible after creation too,
  // not just in the wizard — the whole point is testing the effect on
  // copies already corrected without recreating the évaluation.
  property bool correctionWeightsPopoverOpen: false
  function openWeightsPopover() { root.correctionWeightsPopoverOpen = true }
  function closeWeightsPopover() { root.correctionWeightsPopoverOpen = false }
  function setCriteriaWeight(rowIndex, points) {
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!classId || !ev) return
    var weights = {}
    for (var k in ev.criteriaWeights) weights[k] = ev.criteriaWeights[k]
    weights[String(rowIndex)] = Math.max(0, Math.min(20, points))
    var updated = CorrectionsStore.withCriteriaWeights(ev, weights)
    root.corrections = CorrectionsStore.setEvaluation(root.corrections, classId, updated)
    root.persistCorrections()
  }

  function resetCriteriaWeights() {
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!classId || !ev) return
    var updated = CorrectionsStore.withCriteriaWeights(ev, {})
    root.corrections = CorrectionsStore.setEvaluation(root.corrections, classId, updated)
    root.persistCorrections()
  }

  // Direct hand-edit of the appreciation text, bypassing the agent
  // entirely — same posture as saveCorrectionAppreciation() for the older
  // pipeline's log popover.
  function saveCompetencyAppreciation(studentId, text) {
    var classId = root.currentCorrectionsClassId()
    if (!classId || !studentId) return
    root.setCorrectionStudentPatch(classId, studentId, { appreciation: String(text || "").trim() })
  }

  // Single exact note now (Gabriel, 2026-09-27) — stored in both
  // noteSevere/noteBienveillante (kept equal) so competencyEffectiveNote()'s
  // override detection doesn't need to change shape.
  function saveCompetencyNote(studentId, note) {
    var classId = root.currentCorrectionsClassId()
    if (!classId || !studentId) return
    var clean = String(note || "").trim()
    root.setCorrectionStudentPatch(classId, studentId, {
      noteSevere: clean,
      noteBienveillante: clean
    })
  }

  function findStudentById(cls, studentId) {
    if (!cls) return null
    for (var i = 0; i < cls.students.length; i++) if (cls.students[i].id === studentId) return cls.students[i]
    return null
  }

  function openCompetencyGridCopy() {
    root.openCorrectionCopy(root.competencyGridPopoverEntry().copyPath)
  }

  // Re-runs the bullet comments ONLY for a "Commentaire guidé" student, from
  // the grid as it currently stands (never re-reads the copy). Since
  // 2026-10-19 (Gabriel) the list is an "exercice de correction": 5 tasks at
  // most in total, least successful criteria first; maxBullets is kept only
  // as an optional override of that ceiling.
  function requestRegenerateCommentBullets(studentId, maxBullets) {
    if (root.correctionRunningStudentId !== "") return
    root.competencyRegenKind = "bullets"
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!classId || !ev || !ev.gridId || !studentId) return
    var grid = CompetencyGrids.findGrid(ev.gridId)
    if (!grid || !grid.bullets) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    root.correctionRunningStudentId = studentId
    root.setCorrectionStudentPatch(classId, studentId, { status: "running", error: "" })
    root._correctionRunContext = { classId: classId, studentId: studentId }
    root._competencyGrid = grid
    root._competencyChecks = entry.competencyChecks
    root._competencyJustifications = entry.competencyJustifications
    root._competencyLog = entry.log
    root._competencyConclusion = entry.conclusionNote
    root._competencyMaxBullets = maxBullets || CommentGuidePromptBuilder.DEFAULT_MAX_BULLETS
    root._competencyAppreciationOnly = true
    root._competencyAddendum = ""
    root.startCommentBullets()
  }

  // "🔄 Rédiger l'appréciation" (Gabriel, 2026-11-07, réintégré): on demand
  // only, never during a correction run. Summarises the per-critère
  // comments AS THEY NOW STAND (palier + justification, after Gabriel has
  // settled the ⚠ doubts) — no copy re-read, grid/note/exercices untouched.
  function requestRegenerateCommentSummary(studentId, maxChars) {
    if (root.correctionRunningStudentId !== "") return
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!classId || !ev || !ev.gridId || !studentId) return
    var grid = CompetencyGrids.findGrid(ev.gridId)
    if (!grid) return
    root.competencyRegenKind = "summary"
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    root.correctionRunningStudentId = studentId
    root.setCorrectionStudentPatch(classId, studentId, { status: "running", error: "" })
    root._correctionRunContext = { classId: classId, studentId: studentId }
    root._competencyGrid = grid
    var prompt = CommentGuidePromptBuilder.buildSummaryPrompt({
      gridName: grid.name, rows: grid.rows,
      checks: entry.competencyChecks, justifications: entry.competencyJustifications,
      maxChars: maxChars || 0
    })
    competencySummaryProc.command = ClaudeRunner.buildCommand(prompt, root.correctionRunAgentOpts())
    competencySummaryProc.running = false
    competencySummaryProc.running = true
  }

  Process {
    id: competencySummaryProc
    stdout: StdioCollector { id: competencySummaryOut; waitForEnd: true }
    stderr: StdioCollector { id: competencySummaryErr; waitForEnd: true }
    onExited: function(exitCode) {
      var ctx = root._correctionRunContext
      if (!ctx) return
      var text = (competencySummaryOut.text || "").trim()
      if (exitCode !== 0 || text === "") {
        root.finalizeCorrectionError((competencySummaryErr.text || "Échec de la génération de l'appréciation.").slice(0, 500))
        return
      }
      root.setCorrectionStudentPatch(ctx.classId, ctx.studentId, { status: "done", appreciation: text, error: "" })
      root._correctionRunContext = null
      root._competencyGrid = null
      root.correctionRunningStudentId = ""
      root.processCorrectionQueue()
    }
  }

  // Per-student "Afficher dans le PDF" boxes (Gabriel, 2026-10-19).
  function setCommentPdfFlag(studentId, field, value) {
    var classId = root.currentCorrectionsClassId()
    if (!classId || !studentId) return
    var patch = {}
    patch[field] = !!value
    root.setCorrectionStudentPatch(classId, studentId, patch)
  }

  function competencyIsHybrid() {
    var ev = root.activeEvaluation()
    var g = (ev && ev.gridId) ? CompetencyGrids.findGrid(ev.gridId) : null
    return !!(g && g.hybrid)
  }

  function evaluationUsesBullets(ev) {
    var g = (ev && ev.gridId) ? CompetencyGrids.findGrid(ev.gridId) : null
    return !!(g && g.bullets)
  }

  function commentBulletsCopyText(entry) {
    var out = (entry.commentBullets || []).map(function(b) { return "- " + b.text })
    if (entry.appreciation) out.push("", entry.appreciation)
    return out.join("\n")
  }

  function removeCommentBullet(studentId, bulletId) {
    var ev = root.activeEvaluation()
    if (!ev) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), studentId, {
      commentBullets: entry.commentBullets.filter(function(b) { return b.id !== bulletId })
    })
  }

  // "✏ Modifier" on a task: rewords it for THIS copy only (the bank entry it
  // came from is never touched). An empty text is ignored.
  function editCommentBullet(studentId, bulletId, text) {
    var t = String(text || "").trim()
    var ev = root.activeEvaluation()
    if (!t || !ev || !studentId) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), studentId, {
      commentBullets: entry.commentBullets.map(function(b) {
        return b.id !== bulletId ? b : { id: b.id, text: t, tag: b.tag, bankId: b.bankId, isNew: b.isNew }
      })
    })
  }

  // Validates an agent-written bullet: saves it to the shared comments bank
  // and marks it as no longer "new" on this copy.
  function validateCommentBullet(studentId, bulletId) {
    var ev = root.activeEvaluation()
    if (!ev) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    var updated = entry.commentBullets.map(function(b) {
      if (b.id !== bulletId) return b
      root.upsertEvalCommentToBank(b.text, b.tag || "Divers")
      return { id: b.id, text: b.text, tag: b.tag, bankId: b.bankId, isNew: false }
    })
    root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), studentId, { commentBullets: updated })
  }

  // Manual bullet typed in the Compétences popover (same "Commentaires"
  // UX as Eval. Compétences). isNew = not in the comments bank yet, which is
  // what shows its "＋ Banque" button.
  function addCorrectionCommentBullet(studentId, text) {
    var t = String(text || "").trim()
    var ev = root.activeEvaluation()
    if (!t || !ev || !studentId) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), studentId, {
      commentBullets: entry.commentBullets.concat([{ id: CommentsBankStore.makeId(), text: t, tag: "", bankId: "", isNew: true }])
    })
  }

  // "📚 Insérer depuis la banque" from the Compétences popover: the shared
  // comment-bank overlay, but its pick lands on the correction's bullets
  // instead of Eval. Compétences' comments (commentBankTarget routes it).
  property string commentBankTarget: "eval"
  function openCorrectionCommentBank() {
    root.commentBankTarget = "correction"
    root.evalCommentBankPopoverOpen = true
  }

  // ---- Compétences popover: PDF export (Gabriel, 2026-09-27) -------------
  //
  // Reuses the exact same shared path-entry bar as "Eval. Compétences" own
  // export (root.pathBarMode, see confirmPathEntry()) — the popover closes
  // first since it's a full-screen modal that would otherwise sit on top
  // of that bar. `includeJustifications` is carried across that gap as a
  // plain property rather than a function argument, set by the popover's
  // own toggle right before it closes.
  property bool competencyExportIncludeJustifications: false
  property string _competencyExportStudentId: ""
  property string competencyPdfExportError: ""
  property string competencyPdfExportedPath: ""
  property string _pendingCompetencyPdfPath: ""
  readonly property string competencyExportSrcPath: root.stateDir + "/.ghclasses-competency-export.typ"
  property string _competencyExportLastSrc: ""

  function requestExportCompetencyPdf(studentId, includeJustifications) {
    root._competencyExportStudentId = studentId
    root.competencyExportIncludeJustifications = includeJustifications
    root.closeCompetencyGridPopover()
    var cls = root.activeClass()
    var student = root.findStudentById(cls, studentId)
    root.pathBarMode = "exportCompetencyPdf"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/competences-" + root.slugify(student ? Store.studentLabel(student) : studentId) + "-" + ts + ".pdf"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function buildCompetencyTypst(studentId) {
    var ev = root.activeEvaluation()
    var cls = root.activeClass()
    if (!ev || !ev.gridId || !cls) return ""
    var grid = CompetencyGrids.findGrid(ev.gridId)
    var student = root.findStudentById(cls, studentId)
    if (!grid || !student) return ""
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    var effectiveNote = root.competencyEffectiveNote(studentId)
    var payload = {
      checks: entry.competencyChecks,
      appreciation: (root.evaluationUsesBullets(ev) && !entry.pdfShowAppreciation) ? "" : entry.appreciation,
      note: effectiveNote.severe || "",
      justifications: entry.competencyJustifications,
      includeJustifications: root.competencyExportIncludeJustifications,
      // Gabriel, 2026-09-27: note en gras à la fin du paragraphe
      // d'appréciation, plus de section séparée — voir buildTypstSource().
      inlineNote: true,
      comments: root.evaluationUsesBullets(ev) ? (entry.pdfShowComments ? entry.commentBullets : []) : [],
      bulletsMode: root.evaluationUsesBullets(ev),
      plan: ((grid.hybrid || grid.hasPlan) && entry.pdfShowPlan) ? entry.plan : ""
    }
    return CompetencyGrids.buildTypstSource(Store.studentLabel(student), cls.name, grid, payload, ev.title)
  }

  function startCompetencyPdfExport(destPath) {
    var src = root.buildCompetencyTypst(root._competencyExportStudentId)
    if (!src) return
    root.competencyPdfExportError = ""
    root.competencyPdfExportedPath = ""
    root._pendingCompetencyPdfPath = destPath
    if (src === root._competencyExportLastSrc) {
      root._startCompetencyPdfCompile()
    } else {
      root._competencyExportLastSrc = src
      competencyExportSrcFile.setText(src)
    }
  }

  function _startCompetencyPdfCompile() {
    competencyPdfCompileProc.command = ["typst", "compile", root.competencyExportSrcPath, root._pendingCompetencyPdfPath]
    competencyPdfCompileProc.running = false
    competencyPdfCompileProc.running = true
  }

  FileView {
    id: competencyExportSrcFile
    path: root.competencyExportSrcPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startCompetencyPdfCompile()
  }

  Process {
    id: competencyPdfCompileProc
    stderr: StdioCollector { id: competencyPdfCompileErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.competencyPdfExportError = (competencyPdfCompileErr.text || "Échec de l'export PDF.").slice(0, 500)
        return
      }
      root.competencyPdfExportedPath = root._pendingCompetencyPdfPath
    }
  }

  function isCorrectionQueued(studentId) {
    for (var i = 0; i < root.correctionQueue.length; i++) if (root.correctionQueue[i].studentId === studentId) return true
    return false
  }

  // ---- row actions: open copy / copy typst code -------------------------

  Process { id: correctionOpenProc }
  function openCorrectionCopy(path) {
    if (!path) return
    correctionOpenProc.command = ["xdg-open", path]
    correctionOpenProc.running = false
    correctionOpenProc.running = true
  }

  property string correctionCopyFeedback: ""
  Process {
    id: correctionCopyProc
    onExited: function(exitCode) {
      root.correctionCopyFeedback = exitCode === 0 ? "Copié !" : "Échec de la copie."
      correctionCopyFeedbackTimer.restart()
    }
  }
  Timer { id: correctionCopyFeedbackTimer; interval: 2000; repeat: false; onTriggered: root.correctionCopyFeedback = "" }
  function copyCorrectionAppreciation(text) {
    if (!text) return
    correctionCopyProc.command = ["wl-copy", text]
    correctionCopyProc.running = false
    correctionCopyProc.running = true
  }

  // ---- log popover --------------------------------------------------------

  property string correctionLogPopoverStudentId: ""
  function openCorrectionLog(studentId) { root.correctionLogPopoverStudentId = studentId }
  function closeCorrectionLog() { root.correctionLogPopoverStudentId = "" }

  function correctionLogEntry() {
    var ev = root.activeEvaluation()
    if (!ev || !root.correctionLogPopoverStudentId) return CorrectionsStore.emptyStudentEntry()
    return CorrectionsStore.studentEntry(ev, root.correctionLogPopoverStudentId)
  }

  function correctionLogStudentLabel() {
    var cls = root.activeClass()
    if (!cls) return ""
    for (var i = 0; i < cls.students.length; i++) {
      if (cls.students[i].id === root.correctionLogPopoverStudentId) return Store.studentLabel(cls.students[i])
    }
    return ""
  }

  // Parsed one-item-per-line view of the currently open student's log —
  // empty for RAS or for an older free-text log written before this
  // format existed (CorrectionLogPopover falls back to the raw text then).
  function correctionLogItems() {
    return CorrectionsStore.parseLogItems(root.correctionLogEntry().log)
  }

  function setCorrectionLogItemState(studentId, index, status, comment) {
    var classId = root.currentCorrectionsClassId()
    var ev = CorrectionsStore.getEvaluation(root.corrections, classId)
    if (!ev) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    var states = {}
    for (var k in entry.logItemStates) states[k] = entry.logItemStates[k]
    states[String(index)] = { status: status, comment: String(comment || "") }
    root.setCorrectionStudentPatch(classId, studentId, { logItemStates: states })
  }

  // ---- reformulation: revise the existing appreciation from log comments,
  // without a full recorrection (Gabriel, 2026-09-18 — "long, lent et
  // inutilement cher"). Only folds in items Gabriel actually commented on;
  // validated/ignored items are left alone.

  property bool correctionReformulating: false
  property var _reformulateContext: null // {classId, studentId, addressedIndexes: [...]}

  function requestReformulateAppreciation(studentId) {
    var ev = root.activeEvaluation()
    var classId = root.currentCorrectionsClassId()
    if (!ev || !classId) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    if (!entry.appreciation) return
    var items = CorrectionsStore.parseLogItems(entry.log)
    var comments = []
    var addressedIndexes = []
    for (var i = 0; i < items.length; i++) {
      var st = entry.logItemStates[String(i)]
      if (st && st.status === "commented" && st.comment) {
        comments.push({ item: items[i], comment: st.comment })
        addressedIndexes.push(i)
      }
    }
    if (comments.length === 0) return
    root._reformulateContext = { classId: classId, studentId: studentId, addressedIndexes: addressedIndexes }
    root.correctionReformulating = true
    var prompt = CorrectionPromptBuilder.buildReformulatePrompt({
      currentAppreciation: entry.appreciation, comments: comments
    })
    reformulateProc.command = ClaudeRunner.buildCommand(prompt)
    reformulateProc.running = false
    reformulateProc.running = true
  }

  Process {
    id: reformulateProc
    stdout: StdioCollector { id: reformulateOut; waitForEnd: true }
    stderr: StdioCollector { id: reformulateErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.correctionReformulating = false
      var ctx = root._reformulateContext
      root._reformulateContext = null
      if (!ctx) return
      if (exitCode !== 0) {
        root.correctionCopyFeedback = (reformulateErr.text || "Échec de la reformulation.").slice(0, 200)
        correctionCopyFeedbackTimer.restart()
        return
      }
      var newText = (reformulateOut.text || "").trim()
      if (!newText) return
      var ev = CorrectionsStore.getEvaluation(root.corrections, ctx.classId)
      var entry = ev ? CorrectionsStore.studentEntry(ev, ctx.studentId) : CorrectionsStore.emptyStudentEntry()
      var states = {}
      for (var k in entry.logItemStates) states[k] = entry.logItemStates[k]
      for (var i = 0; i < ctx.addressedIndexes.length; i++) {
        states[String(ctx.addressedIndexes[i])] = { status: "validated", comment: "" }
      }
      root.setCorrectionStudentPatch(ctx.classId, ctx.studentId, { appreciation: newText, logItemStates: states })
    }
  }

  // Gabriel's own progress marker (see CorrectionsStore.js header comment
  // on the `reviewed` field) — lets a multi-day review session (several
  // flagged copies to re-read) pick up where it left off.
  function toggleCorrectionReviewed(studentId) {
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!ev) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    root.setCorrectionStudentPatch(classId, studentId, { reviewed: !entry.reviewed })
  }

  // Validates one of the agent's three proposed grades for a student —
  // clicking the already-selected one clears the selection instead of
  // re-selecting it (see Gabriel, 2026-09-13: click turns it green).
  function selectCorrectionGrade(studentId, gradeKey) {
    var classId = root.currentCorrectionsClassId()
    var ev = root.activeEvaluation()
    if (!ev) return
    var entry = CorrectionsStore.studentEntry(ev, studentId)
    var next = entry.selectedGrade === gradeKey ? "" : gradeKey
    root.setCorrectionStudentPatch(classId, studentId, { selectedGrade: next })
  }

  // ---- log popover actions: hand-edit / one-shot addendum + recorrect ----

  // Bypasses the agent entirely — a fix too small to justify a re-run.
  function saveCorrectionAppreciation(studentId, text) {
    root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), studentId, { appreciation: String(text || "").trim() })
  }

  // Saved without triggering a run, so Gabriel can jot it down now and
  // relaunch later from the row's own "🔁 Recorriger" button.
  function saveCorrectionAddendum(studentId, text) {
    root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), studentId, { addendum: String(text || "").trim() })
  }

  function recorrectWithAddendum(studentId, addendumText) {
    root.saveCorrectionAddendum(studentId, addendumText)
    root.requestCorrectStudent(studentId)
    root.closeCorrectionLog()
  }

  // ---- manuscrit/tapuscrit settings popover -------------------------------
  //
  // Before the évaluation exists, this popover edits the draft fields
  // above; after, it edits the live evaluation directly (evaluation-level
  // fields, distinct from setCorrectionStudentPatch which only ever
  // touches one student's entry).

  property bool correctionWritingPopoverOpen: false
  function openCorrectionWritingSettings() { root.correctionWritingPopoverOpen = true }
  function closeCorrectionWritingSettings() { root.correctionWritingPopoverOpen = false }

  function applyCorrectionWritingSettings(mode, exceptionIds) {
    var ev = root.activeEvaluation()
    if (ev) {
      var classId = root.currentCorrectionsClassId()
      var updated = CorrectionsStore.withWritingSettings(ev, mode, exceptionIds)
      root.corrections = CorrectionsStore.setEvaluation(root.corrections, classId, updated)
      root.persistCorrections()
    } else {
      root.correctionDraftWritingMode = mode === "tapuscrit" ? "tapuscrit" : "manuscrit"
      root.correctionDraftWritingExceptions = exceptionIds || []
    }
    root.correctionWritingPopoverOpen = false
  }

  // The medium for ONE student's copy: the evaluation's overall mode,
  // flipped if that student is listed as an exception.
  function studentWritingMode(studentId) {
    var ev = root.activeEvaluation()
    if (!ev) return "manuscrit"
    var isException = ev.writingExceptions.indexOf(studentId) !== -1
    if (!isException) return ev.writingMode
    return ev.writingMode === "manuscrit" ? "tapuscrit" : "manuscrit"
  }

  // ---- agent "générer" wizard placeholder ---------------------------------
  // The consignes counterpart (ui/ConsignesWizardPopover.qml + its save
  // plumbing) is retired — consigne.md is now generated automatically at
  // évaluation-creation time, see finishCorrectionCreation()/
  // finalizeCorrectionCreation() above (Gabriel, 2026-09-24). The popover
  // file itself is left on disk, unwired, rather than deleted (this plugin
  // has uncommitted work, so there's no git history to recover it from).


  // ---- final Typst export placeholder (waiting on the sticker-sheet
  // template, same status as addAppreciationToLabelSheet() above) --------

  property string correctionsTypstFeedback: ""
  function generateCorrectionsTypstPage() {
    root.correctionsTypstFeedback = "Bientôt disponible — en attente du gabarit Typst pour les corrections."
    correctionsTypstFeedbackTimer.restart()
  }
  Timer { id: correctionsTypstFeedbackTimer; interval: 2500; repeat: false; onTriggered: root.correctionsTypstFeedback = "" }

  // ---- feature 4: évaluation par compétences ---------------------------------

  property string evaluationGridId: CompetencyGrids.GRIDS.length > 0 ? CompetencyGrids.GRIDS[0].id : ""
  property string evaluationStudentId: ""
  // Checkbox columns stay a fixed, narrow width; the "Critères" column
  // takes whatever's left of the row, so it grows/shrinks with the window
  // and stays as wide as possible. Column headers wrap onto 2-3 lines at
  // this width (e.g. "Insuffisamment maîtrisé") — accepted trade-off.
  readonly property real evalCellColWidth: Style.space(62)
  readonly property real evalCellsTotalWidth: 4 * root.evalCellColWidth + 4 * Style.spacing.xs

  function activeEvaluationGrid() {
    return CompetencyGrids.findGrid(root.evaluationGridId)
  }

  function evaluationStudent() {
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId) return null
    for (var i = 0; i < cls.students.length; i++) {
      if (cls.students[i].id === root.evaluationStudentId) return cls.students[i]
    }
    return null
  }

  function evaluationGridEntry() {
    var s = root.evaluationStudent()
    return (s && s.competencyGrids && s.competencyGrids[root.evaluationGridId]) || null
  }

  // Gabriel, 2026-10-03, redefined 2026-10-07: lets him spot an
  // absent/forgotten student at a glance in the "Élève" dropdown while
  // correcting a whole class — "corrigé" means every checkable row of the
  // CURRENT grid has a level checked. Checked against the actual binôme
  // data (plenty of pairs with a fully-checked grid but no written
  // appréciation — that text stays optional for this tab), not the
  // Corrections tab's own entry.appreciation !== "" idiom, which doesn't
  // fit here. Same checks object both binôme partners share (mirrored by
  // _evalWriteEntry), so this naturally marks both of them done together.
  function evaluationStudentDone(student) {
    var grid = root.activeEvaluationGrid()
    var entry = student && student.competencyGrids && student.competencyGrids[root.evaluationGridId]
    if (!grid || !entry) return false
    var checks = entry.checks || {}
    var anyCheckable = false
    for (var i = 0; i < grid.rows.length; i++) {
      if (!grid.rows[i].checkable) continue
      anyCheckable = true
      if (checks[i] === undefined || checks[i] === null) return false
    }
    return anyCheckable
  }

  // ---- binômes (Gabriel, 2026-10-06) ------------------------------------
  // Pair work: two students share ONE evaluation on the current grid. The
  // link lives in each partner's grid entry (Store.js's groupe/groupeAt),
  // so it's scoped to this grid and disappears with "🗑 Réinitialiser la
  // classe" like the rest of the entry. Every write goes through
  // _evalWriteEntry(), which mirrors the entry onto the partner — they
  // stay identical until "Aucun" is picked again (dissocier), after which
  // each keeps its own copy and can diverge.

  function _evalEntryOf(s, gridId) {
    return (s && s.competencyGrids && s.competencyGrids[gridId]) || null
  }

  function _findStudent(cls, id) {
    if (!cls || !id) return null
    for (var i = 0; i < cls.students.length; i++) if (cls.students[i].id === id) return cls.students[i]
    return null
  }

  // Groups (generalized from pairs, 2026-11-15). A member only counts when
  // both sides list each other — a dangling one-sided link (member deleted,
  // or half-synced) is ignored. Returns the OTHER members' ids, in roster
  // order.
  function _evalGroupIdsOf(cls, studentId, gridId) {
    var entry = root._evalEntryOf(root._findStudent(cls, studentId), gridId)
    var listed = Store.entryGroupe(entry)
    if (!listed.length) return []
    var out = []
    ;(cls.students || []).forEach(function(s) {
      if (s.id === studentId || listed.indexOf(s.id) === -1) return
      if (Store.entryGroupe(root._evalEntryOf(s, gridId)).indexOf(studentId) !== -1) out.push(s.id)
    })
    return out
  }

  // "A / B / C" for a student and their group, in roster order.
  function _evalGroupLabelOf(cls, studentId, gridId) {
    var ids = root._evalGroupIdsOf(cls, studentId, gridId)
    if (!ids.length) {
      var solo = root._findStudent(cls, studentId)
      return solo ? Store.studentLabel(solo) : ""
    }
    ids.push(studentId)
    return (cls.students || []).filter(function(s) { return ids.indexOf(s.id) !== -1 }).map(Store.studentLabel).join(" / ")
  }

  function evaluationGroupIds() {
    return root._evalGroupIdsOf(root.activeClass(), root.evaluationStudentId, root.evaluationGridId)
  }

  // "Élève 1 / Élève 2 / ..." for the export header, or just the student alone.
  function evaluationStudentsLabel() {
    if (!root.evaluationStudent()) return ""
    return root._evalGroupLabelOf(root.activeClass(), root.evaluationStudentId, root.evaluationGridId)
  }

  function _evalEntryHasData(entry) {
    if (!entry) return false
    return Object.keys(entry.checks || {}).length > 0 || !!entry.appreciation || !!entry.annotationsPositif || !!entry.annotationsNegatif || (entry.comments || []).length > 0 || !!entry.dictee || !!entry.remediation
  }

  function _makeEvalEntry(base, groupe, groupeAt) {
    var b = base || {}
    var checks = {}
    Object.keys(b.checks || {}).forEach(function(k) { checks[k] = b.checks[k] })
    var comments = (b.comments || []).map(function(c) { return { id: c.id, text: c.text, tag: c.tag || "" } })
    return { checks: checks, appreciation: b.appreciation || "", note: "", annotationsPositif: b.annotationsPositif || "", annotationsNegatif: b.annotationsNegatif || "", groupe: (groupe || []).slice(), groupeAt: groupeAt || "", comments: comments, deletedComments: (b.deletedComments || []).slice(), tiersTemps: !!b.tiersTemps, tiersTempsAt: b.tiersTempsAt || "", absent: !!b.absent, absentAt: b.absentAt || "", dictee: b.dictee || "", remediation: b.remediation || "", proposal: root._copyDicteeProposal(b.proposal), proposalAt: b.proposalAt || "" }
  }

  function _copyDicteeProposal(p) {
    if (!p) return null
    var checks = {}
    var justifications = {}
    Object.keys(p.checks || {}).forEach(function(k) { checks[k] = p.checks[k] })
    Object.keys(p.justifications || {}).forEach(function(k) { justifications[k] = p.justifications[k] })
    return { checks: checks, justifications: justifications, appreciation: p.appreciation || "", remediation: p.remediation || "" }
  }

  function _studentWithEvalEntry(s, gridId, entry) {
    var grids = {}
    var existingGrids = s.competencyGrids || {}
    Object.keys(existingGrids).forEach(function(gid) { grids[gid] = existingGrids[gid] })
    grids[gridId] = entry
    return { id: s.id, nom: s.nom, prenom: s.prenom, drawCount: s.drawCount, drawHistory: s.drawHistory, competencyGrids: grids, competencyClearedAt: s.competencyClearedAt, drawExcluded: s.drawExcluded, drawExcludedAt: s.drawExcludedAt, groupExcluded: s.groupExcluded, groupExcludedAt: s.groupExcludedAt }
  }

  // Writes `entry` (no binome fields needed) for the current student on
  // the current grid, and the same content onto the partner if paired.
  // Returns the updated students array; the caller commits it.
  function _evalWriteEntry(students, entry) {
    return root._evalWriteEntryFor(students, root.evaluationStudentId, root.evaluationGridId, entry)
  }

  // Same, for any student/grid — the dictée's asynchronous results
  // (transcription, agent) land on the copy they were started for, even
  // if Gabriel has moved on to another student in the meantime.
  function _evalWriteEntryFor(students, selfId, gridId, entry) {
    var cls = root.activeClass()
    var groupIds = root._evalGroupIdsOf(cls, selfId, gridId)
    var current = root._evalEntryOf(root._findStudent(cls, selfId), gridId) || {}
    return students.map(function(s) {
      if (s.id === selfId) return root._studentWithEvalEntry(s, gridId, root._makeEvalEntry(entry, Store.entryGroupe(current), Store.entryGroupeAt(current)))
      if (groupIds.indexOf(s.id) !== -1) {
        // 1/3 temps is personal: each member keeps their OWN setting.
        var own = root._evalEntryOf(s, gridId)
        var partnerEntry = root._makeEvalEntry(entry, Store.entryGroupe(own), Store.entryGroupeAt(own))
        partnerEntry.tiersTemps = !!(own && own.tiersTemps)
        partnerEntry.tiersTempsAt = (own && own.tiersTempsAt) || ""
        partnerEntry.absent = !!(own && own.absent)
        partnerEntry.absentAt = (own && own.absentAt) || ""
        return root._studentWithEvalEntry(s, gridId, partnerEntry)
      }
      return s
    })
  }

  function _commitEvalStudents(cls, students, intitules) {
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: students, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: intitules !== undefined ? intitules : cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    if (root.syncDir) root.runSync()
  }

  // Classmates offered in the "Ajouter au groupe" dropdown: everyone not
  // already in a group on this grid (current members excluded too).
  function evaluationGroupAddOptions() {
    var cls = root.activeClass()
    var out = [{ value: "", label: "— Choisir —" }]
    if (!cls || !root.evaluationStudentId) return out
    cls.students.forEach(function(s) {
      if (s.id === root.evaluationStudentId) return
      if (root._evalGroupIdsOf(cls, s.id, root.evaluationGridId).length) return
      out.push({ value: s.id, label: Store.studentLabel(s) })
    })
    return out
  }

  // "Retirer du groupe": every member, the current student included.
  function evaluationGroupRemoveOptions() {
    var cls = root.activeClass()
    var out = [{ value: "", label: "— Choisir —" }]
    if (!cls || !root.evaluationStudentId) return out
    var ids = root.evaluationGroupIds()
    ids.push(root.evaluationStudentId)
    cls.students.forEach(function(s) {
      if (ids.indexOf(s.id) !== -1) out.push({ value: s.id, label: Store.studentLabel(s) })
    })
    return out
  }

  // "Élève" dropdown (Gabriel, 2026-10-07): a binôme is ONE evaluation, so
  // listing both partners separately just makes him hunt down each half of
  // every pair by hand (e.g. to re-export after a barème change). Collapse
  // each pair into a single "A / B" row instead — same √ done-ness either
  // way since they share the same checks (see evaluationStudentDone) — and
  // keep only solo students on their own. Mirrors the "Binôme" dropdown's
  // own existing convention of dropping an already-paired classmate from
  // its list.
  function evaluationStudentListOptions() {
    var cls = root.activeClass()
    var out = [{ value: "", label: "— Sélectionner un élève —" }]
    if (!cls) return out
    var gridId = root.evaluationGridId
    var seen = {}
    cls.students.forEach(function(s) {
      if (seen[s.id]) return
      var label = root._evalGroupLabelOf(cls, s.id, gridId)
      out.push({ value: s.id, label: (root.evaluationStudentAbsent(s) ? "🟥 " : (root.evaluationStudentDone(s) ? "✅ " : "")) + label })
      seen[s.id] = true
      root._evalGroupIdsOf(cls, s.id, gridId).forEach(function(m) { seen[m] = true })
    })
    return out
  }

  // The dropdown's own `value` must match one of evaluationStudentListOptions()'s
  // entries or its trigger falls back to showing the raw id — if the
  // selected student is a pair's "second half" collapsed away above,
  // display the representative (whichever of the two appears first in the
  // roster) instead. root.evaluationStudentId itself is left untouched:
  // every read/write already goes through the shared, mirrored entry, so
  // which of the two ids is "self" internally doesn't matter.
  function evaluationStudentDisplayId(id) {
    var cls = root.activeClass()
    if (!cls || !id) return id
    var members = root._evalGroupIdsOf(cls, id, root.evaluationGridId)
    if (!members.length) return id
    members.push(id)
    for (var i = 0; i < cls.students.length; i++) {
      if (members.indexOf(cls.students[i].id) !== -1) return cls.students[i].id
    }
    return id
  }

  property string evaluationPairPendingId: "" // student awaiting "écraser ?" confirmation before joining

  function addToEvaluationGroup(id) {
    root.flushEvaluationFieldsIfPending()
    var cls = root.activeClass()
    if (!id || !cls || !root.evaluationStudentId || id === root.evaluationStudentId) return
    if (root.evaluationGroupIds().indexOf(id) !== -1) return
    if (root._evalEntryHasData(root._evalEntryOf(root._findStudent(cls, id), root.evaluationGridId))) {
      root.evaluationPairPendingId = id
      return
    }
    root._applyAddToGroup(id)
  }

  function cancelEvaluationPair() { root.evaluationPairPendingId = "" }
  function confirmEvaluationPair() {
    var id = root.evaluationPairPendingId
    root.evaluationPairPendingId = ""
    root._applyAddToGroup(id)
  }

  // The new member receives the current student's evaluation, overwriting
  // its own (1/3 temps and absence stay personal); every member's `groupe`
  // is rewritten to the full member list minus themselves.
  function _applyAddToGroup(id) {
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId || !id) return
    var selfId = root.evaluationStudentId
    var gridId = root.evaluationGridId
    var now = new Date().toISOString()
    var members = root.evaluationGroupIds()
    members.push(selfId)
    members.push(id)
    var current = root._evalEntryOf(root._findStudent(cls, selfId), gridId)
    var updatedStudents = cls.students.map(function(s) {
      if (members.indexOf(s.id) === -1) return s
      var others = members.filter(function(m) { return m !== s.id })
      var base = s.id === selfId ? current : Object.assign({}, current)
      var own = root._evalEntryOf(s, gridId)
      var entry = root._makeEvalEntry(base, others, now)
      if (s.id !== selfId) {
        entry.tiersTemps = !!(own && own.tiersTemps)
        entry.tiersTempsAt = (own && own.tiersTempsAt) || ""
        entry.absent = !!(own && own.absent)
        entry.absentAt = (own && own.absentAt) || ""
      }
      return root._studentWithEvalEntry(s, gridId, entry)
    })
    root._commitEvalStudents(cls, updatedStudents)
    root.loadEvaluationFields()
  }

  // Removes `leavingId` from the current student's group: they keep their
  // own copy of the evaluation, the others stay together.
  function removeFromEvaluationGroup(leavingId) {
    root.flushEvaluationFieldsIfPending()
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId || !leavingId) return
    var gridId = root.evaluationGridId
    var members = root.evaluationGroupIds()
    members.push(root.evaluationStudentId)
    if (members.indexOf(leavingId) === -1) return
    root._applyLeaveGroup(cls, members, leavingId, gridId)
    root.loadEvaluationFields()
  }

  function _applyLeaveGroup(cls, members, leavingId, gridId) {
    var now = new Date().toISOString()
    var updatedStudents = cls.students.map(function(s) {
      if (members.indexOf(s.id) === -1) return s
      var others = s.id === leavingId ? [] : members.filter(function(m) { return m !== s.id && m !== leavingId })
      return root._studentWithEvalEntry(s, gridId, root._makeEvalEntry(root._evalEntryOf(s, gridId), others, now))
    })
    root._commitEvalStudents(cls, updatedStudents)
  }

  // Unlike checks/appreciation/note, the intitulé (assignment title) lives
  // on the Class, not the Student — it's the same for every student
  // evaluated on this grid, typed once rather than retyped per student.
  function evaluationIntitule() {
    var cls = root.activeClass()
    var intitules = (cls && cls.competencyIntitules) || {}
    return intitules[root.evaluationGridId] || ""
  }

  // ---- per-criterion points ("⚖️ Répartir les points"), Gabriel 2026-10-01 ----
  // Same idea as the Corrections tab's own criteriaWeights, but scoped per
  // (classe, grille) on the Class rather than per-évaluation — see
  // Store.js's Class schema comment. Persistent, never auto-recomputed;
  // the Note is always the live sum of checked paliers × these weights
  // (evaluationComputedNote() below), there is no separate stored note
  // anymore (Gabriel, 2026-10-01: "l'emplacement des notes renvoie
  // toujours la somme des points selon les cases cochées").

  function evaluationWeights() {
    var cls = root.activeClass()
    var all = (cls && cls.competencyWeights) || {}
    return all[root.evaluationGridId] || {}
  }

  property bool evaluationWeightsPopoverOpen: false
  function openEvaluationWeightsPopover() { root.evaluationWeightsPopoverOpen = true }
  function closeEvaluationWeightsPopover() { root.evaluationWeightsPopoverOpen = false }

  function setEvaluationWeight(rowIndex, points) {
    var cls = root.activeClass()
    if (!cls || !root.evaluationGridId) return
    var all = {}
    var existingAll = cls.competencyWeights || {}
    Object.keys(existingAll).forEach(function(gid) { all[gid] = existingAll[gid] })
    var rows = {}
    var existingRows = all[root.evaluationGridId] || {}
    Object.keys(existingRows).forEach(function(k) { rows[k] = existingRows[k] })
    rows[String(rowIndex)] = Math.max(0, Math.min(root.evaluationBaremeTotal(), points))
    all[root.evaluationGridId] = rows
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: cls.students, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: all, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    if (root.syncDir) root.runSync()
  }

  function resetEvaluationWeights() {
    var cls = root.activeClass()
    if (!cls || !root.evaluationGridId) return
    var all = {}
    var existingAll = cls.competencyWeights || {}
    Object.keys(existingAll).forEach(function(gid) { all[gid] = existingAll[gid] })
    delete all[root.evaluationGridId]
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: cls.students, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: all, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    if (root.syncDir) root.runSync()
  }

  // Grading scale for this (classe, grille) — 5/10/15/20 (Gabriel,
  // 2026-10-02, extended 2026-10-07). Changing it also converts the
  // "⚖️ Répartir les points" weights to the new scale, so every note on
  // this grid is recomputed in proportion (see CompetencyGrids.scaleWeights).
  function evaluationBaremeTotal() {
    var cls = root.activeClass()
    var all = (cls && cls.competencyBaremeTotal) || {}
    return all[root.evaluationGridId] || 20
  }

  function setEvaluationBaremeTotal(total) {
    var cls = root.activeClass()
    if (!cls || !root.evaluationGridId) return
    var all = {}
    var existingAll = cls.competencyBaremeTotal || {}
    Object.keys(existingAll).forEach(function(gid) { all[gid] = existingAll[gid] })
    var oldTotal = root.evaluationBaremeTotal()
    var newTotal = CompetencyGrids.normalizeBaremeTotal(total)
    if (newTotal === oldTotal) return
    all[root.evaluationGridId] = newTotal
    var weights = {}
    var existingWeights = cls.competencyWeights || {}
    Object.keys(existingWeights).forEach(function(gid) { weights[gid] = existingWeights[gid] })
    if (weights[root.evaluationGridId]) weights[root.evaluationGridId] = CompetencyGrids.scaleWeights(weights[root.evaluationGridId], oldTotal, newTotal)
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: cls.students, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: weights, competencyBaremeTotal: all }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    if (root.syncDir) root.runSync()
  }

  // The only place the Note is computed — never cached/stored (see
  // [[gh-corrections-plugin]]'s "Stale note incident" for why: a recipe
  // this cheap to recompute should never risk going stale).
  function evaluationComputedNote() {
    var grid = root.activeEvaluationGrid()
    if (!grid) return ""
    var entry = root.evaluationGridEntry()
    return root.evalNoteOf(grid, entry, root.evaluationWeights())
  }

  // Note of one student's grid entry, with the "1/3 temps" adjustment when
  // that student has it ticked (same rule as the Corrections tab).
  function evalNoteOf(grid, entry, weights) {
    var base = CompetencyGrids.computeWeightedNote(grid, entry ? entry.checks : {}, weights).severe
    if (base !== "" && entry && entry.tiersTemps) return CompetencyGrids.applyTiersTemps(base, root.evaluationBaremeTotal())
    return base
  }

  // Note before the 1/3 temps adjustment, or "" when it is not applied to
  // this entry — the exports print both when present.
  function evalNoteBaseOf(grid, entry, weights) {
    if (!entry || !entry.tiersTemps) return ""
    return CompetencyGrids.computeWeightedNote(grid, entry.checks, weights).severe
  }

  function evaluationBaseNote() {
    var grid = root.activeEvaluationGrid()
    if (!grid) return ""
    var entry = root.evaluationGridEntry()
    return CompetencyGrids.computeWeightedNote(grid, entry ? entry.checks : {}, root.evaluationWeights()).severe
  }

  function evaluationTiersTemps() {
    var entry = root.evaluationGridEntry()
    return !!(entry && entry.tiersTemps)
  }

  function toggleEvaluationTiersTemps() {
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId) return
    var entry = root._makeEvalEntry(root.evaluationGridEntry())
    entry.tiersTemps = !entry.tiersTemps
    entry.tiersTempsAt = new Date().toISOString()
    root._commitEvalStudents(cls, root._evalWriteEntry(cls.students, entry))
  }

  function evaluationAbsent() {
    var entry = root.evaluationGridEntry()
    return !!(entry && entry.absent)
  }

  function toggleEvaluationAbsent() {
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId) return
    var entry = root._makeEvalEntry(root.evaluationGridEntry())
    entry.absent = !entry.absent
    entry.absentAt = new Date().toISOString()
    root._commitEvalStudents(cls, root._evalWriteEntry(cls.students, entry))
  }

  function evaluationStudentAbsent(student) {
    var e = student && student.competencyGrids && student.competencyGrids[root.evaluationGridId]
    return !!(e && e.absent)
  }

  // Counter under the student list: units (a binôme counts for one, like the
  // dropdown) minus absents minus already-corrected copies.
  function evaluationCounts() {
    var cls = root.activeClass()
    var res = { total: 0, absent: 0, done: 0, todo: 0 }
    if (!cls) return res
    var gridId = root.evaluationGridId
    var seen = {}
    cls.students.forEach(function(s) {
      if (seen[s.id]) return
      seen[s.id] = true
      root._evalGroupIdsOf(cls, s.id, gridId).forEach(function(m) { seen[m] = true })
      res.total++
      if (root.evaluationStudentAbsent(s)) res.absent++
      else if (root.evaluationStudentDone(s)) res.done++
    })
    res.todo = res.total - res.absent - res.done
    return res
  }

  function evaluationCountsText() {
    var c = root.evaluationCounts()
    return c.todo + " copie" + (c.todo > 1 ? "s" : "") + " à corriger  ·  " + c.done + " corrigée" + (c.done > 1 ? "s" : "") + "  ·  " + c.absent + " absent" + (c.absent > 1 ? "s" : "") + "  (sur " + c.total + ")"
  }

  // -1 = unchecked. Reads straight off the student object (no local
  // sanitize pass on this path — see the rest of this file's convention of
  // sanitizing only on load/sync, trusting in-app mutations).
  function evaluationCheckedCol(rowIndex) {
    var entry = root.evaluationGridEntry()
    var checks = entry ? entry.checks : null
    if (!checks) return -1
    var v = checks[rowIndex]
    return (v === undefined || v === null) ? -1 : v
  }

  // Clicking an already-checked cell unchecks it (radio-with-off, not a
  // strict radio group), matching "une seule case cochée par ligne" while
  // still letting Gabriel clear a mis-click. Preserves whatever
  // appreciation/note this student/grid already has.
  function setEvaluationCheck(rowIndex, colIndex) {
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId) return
    var entry = root._makeEvalEntry(root.evaluationGridEntry())
    if (entry.checks[rowIndex] === colIndex) delete entry.checks[rowIndex]
    else entry.checks[rowIndex] = colIndex
    // A click on a row the dictée agent made a proposal for settles it:
    // the teacher has decided, whichever cell he clicked.
    if (entry.proposal && entry.proposal.checks[rowIndex] !== undefined) {
      delete entry.proposal.checks[rowIndex]
      delete entry.proposal.justifications[rowIndex]
      root._tidyDicteeProposal(entry)
    }
    root._commitEvalStudents(cls, root._evalWriteEntry(cls.students, entry))
  }

  // Clears this grid's data (checks/appréciation/note) for one student, or
  // for every student in the class at once — Gabriel's own workflow: he
  // revisits/harmonizes copies after the fact, so nothing here is ever
  // cleared automatically. These two buttons (next to "Exporter en PDF")
  // are the only way data is lost, and both go through a confirmation.
  // Scoped to the currently selected grid only (a student's other grid
  // types, if any, are untouched) — Gabriel's explicit call: "au pire je
  // cliquerai une nouvelle fois pour un autre type d'exercice", and he
  // values keeping a student's prior work visible for pedagogical reasons.
  // The intitulé (assignment title, on the Class) is left alone by design
  // — it's not itself an "évaluation", and stays editable as plain text.
  property bool resetEvaluationStudentConfirmOpen: false
  property bool resetEvaluationClassConfirmOpen: false

  function requestResetEvaluationStudent() {
    if (!root.evaluationStudentId) return
    root.resetEvaluationStudentConfirmOpen = true
  }
  function cancelResetEvaluationStudent() { root.resetEvaluationStudentConfirmOpen = false }
  function confirmResetEvaluationStudent() {
    root.resetEvaluationStudentConfirmOpen = false
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId) return
    // The other members keep their copy of the evaluation, minus this student.
    var groupIds = root.evaluationGroupIds()
    var now = new Date().toISOString()
    var updatedStudents = cls.students.map(function(s) {
      if (groupIds.indexOf(s.id) !== -1) return root._studentWithEvalEntry(s, root.evaluationGridId, root._makeEvalEntry(root._evalEntryOf(s, root.evaluationGridId), groupIds.filter(function(m) { return m !== s.id }), now))
      if (s.id !== root.evaluationStudentId) return s
      var grids = {}
      var existingGrids = s.competencyGrids || {}
      Object.keys(existingGrids).forEach(function(gid) { grids[gid] = existingGrids[gid] })
      delete grids[root.evaluationGridId]
      // Tombstones the clear so a sync merge can't resurrect this grid's
      // data from a stale copy — bug found 2026-10-01, see
      // Store.mergeCompetencyGrids()'s own header comment.
      var clearedAt = {}
      var existingClearedAt = s.competencyClearedAt || {}
      Object.keys(existingClearedAt).forEach(function(gid) { clearedAt[gid] = existingClearedAt[gid] })
      clearedAt[root.evaluationGridId] = new Date().toISOString()
      return { id: s.id, nom: s.nom, prenom: s.prenom, drawCount: s.drawCount, drawHistory: s.drawHistory, competencyGrids: grids, competencyClearedAt: clearedAt, drawExcluded: s.drawExcluded, drawExcludedAt: s.drawExcludedAt, groupExcluded: s.groupExcluded, groupExcludedAt: s.groupExcludedAt }
    })
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: updatedStudents, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    if (root.syncDir) root.runSync()
    root.loadEvaluationFields()
  }

  function requestResetEvaluationClass() {
    if (!root.activeClass()) return
    root.resetEvaluationClassConfirmOpen = true
  }
  function cancelResetEvaluationClass() { root.resetEvaluationClassConfirmOpen = false }
  function confirmResetEvaluationClass() {
    root.resetEvaluationClassConfirmOpen = false
    var cls = root.activeClass()
    if (!cls) return
    var updatedStudents = cls.students.map(function(s) {
      var grids = {}
      var existingGrids = s.competencyGrids || {}
      Object.keys(existingGrids).forEach(function(gid) { grids[gid] = existingGrids[gid] })
      delete grids[root.evaluationGridId]
      var clearedAt = {}
      var existingClearedAt = s.competencyClearedAt || {}
      Object.keys(existingClearedAt).forEach(function(gid) { clearedAt[gid] = existingClearedAt[gid] })
      clearedAt[root.evaluationGridId] = new Date().toISOString()
      return { id: s.id, nom: s.nom, prenom: s.prenom, drawCount: s.drawCount, drawHistory: s.drawHistory, competencyGrids: grids, competencyClearedAt: clearedAt, drawExcluded: s.drawExcluded, drawExcludedAt: s.drawExcludedAt, groupExcluded: s.groupExcluded, groupExcludedAt: s.groupExcludedAt }
    })
    var updatedClass = { id: cls.id, name: cls.name, createdAt: cls.createdAt, students: updatedStudents, incompatibilities: cls.incompatibilities, lastResetAt: cls.lastResetAt, competencyIntitules: cls.competencyIntitules, competencyWeights: cls.competencyWeights, competencyBaremeTotal: cls.competencyBaremeTotal }
    root.classes = Store.replaceClass(root.classes, updatedClass)
    root.persistClasses()
    if (root.syncDir) root.runSync()
    root.loadEvaluationFields()
  }

  // ---- local spellcheck for the Appréciation field ---------------------
  // Ported from GH Typst's hunspell-based spellcheck (lib/Spellcheck.js
  // header has the full design rationale) — same two-phase detect/suggest
  // split, just sized for a short paragraph instead of a whole document:
  // no debounce needed (hunspell -l on a handful of words is sub-ms), only
  // the busy/pending guard is kept, to never run two hunspell processes at
  // once against the same scratch file.

  readonly property string spellcheckWordsPath: root.stateDir + "/.ghclasses-spellcheck-words.txt"
  readonly property string spellcheckSuggestPath: root.stateDir + "/.ghclasses-spellcheck-suggest.txt"

  property bool spellcheckAvailable: false
  property string spellcheckDict: ""

  Process {
    id: spellcheckDictDiscoverProc
    command: Spellcheck.buildDiscoverCommand()
    stderr: StdioCollector { id: spellcheckDictDiscoverOut; waitForEnd: true }
    onExited: function(exitCode) {
      root.spellcheckDict = Spellcheck.parseDiscoverOutput(spellcheckDictDiscoverOut.text)
      root.spellcheckAvailable = root.spellcheckDict !== ""
    }
  }

  property var evalMisspelledWords: [] // unique flagged words in the current appréciation text
  property bool _evalSpellcheckBusy: false
  property bool _evalSpellcheckHasPending: false
  property string _evalSpellcheckPendingText: ""
  property var _evalSpellcheckTokens: []
  // Same no-op-write guard as GH Typst's own: FileView never fires onSaved
  // for a byte-identical write, which would otherwise wedge a same-content
  // re-check forever.
  property string _evalSpellcheckLastWordsInput: ""

  function requestEvalSpellcheck(text) {
    if (!root.spellcheckAvailable) return
    if (root._evalSpellcheckBusy) {
      root._evalSpellcheckPendingText = text
      root._evalSpellcheckHasPending = true
      return
    }
    root._runEvalSpellcheck(text)
  }

  function _runEvalSpellcheck(text) {
    root._evalSpellcheckBusy = true
    var tokens = Spellcheck.tokenize(text)
    root._evalSpellcheckTokens = tokens
    var words = Spellcheck.uniqueWords(tokens)
    if (words.length === 0) {
      root._evalSpellcheckBusy = false
      root.evalMisspelledWords = []
      root._evalSpellcheckDrainPending()
      return
    }
    var input = Spellcheck.buildDetectInput(words)
    if (input === root._evalSpellcheckLastWordsInput) {
      root._startEvalSpellcheckDetectProc()
    } else {
      root._evalSpellcheckLastWordsInput = input
      evalSpellcheckWordsFile.setText(input)
    }
  }

  function _startEvalSpellcheckDetectProc() {
    evalSpellcheckDetectProc.command = Spellcheck.buildDetectCommand(root.spellcheckDict).concat([root.spellcheckWordsPath])
    evalSpellcheckDetectProc.running = false
    evalSpellcheckDetectProc.running = true
  }

  FileView {
    id: evalSpellcheckWordsFile
    path: root.spellcheckWordsPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startEvalSpellcheckDetectProc()
  }

  Process {
    id: evalSpellcheckDetectProc
    stdout: StdioCollector { id: evalSpellcheckDetectOut; waitForEnd: true }
    onExited: function(exitCode) {
      var misspelled = Spellcheck.parseDetectOutput(evalSpellcheckDetectOut.text)
      var flagged = []
      var seen = {}
      root._evalSpellcheckTokens.forEach(function(t) {
        if (misspelled[t.word] && !seen[t.word]) { seen[t.word] = true; flagged.push(t.word) }
      })
      root.evalMisspelledWords = flagged
      root._evalSpellcheckBusy = false
      root._evalSpellcheckDrainPending()
    }
  }

  function _evalSpellcheckDrainPending() {
    if (!root._evalSpellcheckHasPending) return
    root._evalSpellcheckHasPending = false
    var text = root._evalSpellcheckPendingText
    root._evalSpellcheckPendingText = ""
    root.requestEvalSpellcheck(text)
  }

  // On-demand suggestions for a clicked flagged word.
  property string evalSuggestWord: ""
  property var evalSuggestions: []
  property bool evalSuggestBusy: false
  property string _evalSuggestLastInput: ""

  function requestEvalSuggestions(word) {
    root.evalSuggestWord = word
    root.evalSuggestions = []
    root.evalSuggestBusy = true
    var input = Spellcheck.buildSuggestInput(word)
    if (input === root._evalSuggestLastInput) {
      root._startEvalSuggestProc()
    } else {
      root._evalSuggestLastInput = input
      evalSpellcheckSuggestFile.setText(input)
    }
  }

  function _startEvalSuggestProc() {
    evalSpellcheckSuggestProc.command = Spellcheck.buildSuggestCommand(root.spellcheckDict).concat([root.spellcheckSuggestPath])
    evalSpellcheckSuggestProc.running = false
    evalSpellcheckSuggestProc.running = true
  }

  FileView {
    id: evalSpellcheckSuggestFile
    path: root.spellcheckSuggestPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startEvalSuggestProc()
  }

  Process {
    id: evalSpellcheckSuggestProc
    stdout: StdioCollector { id: evalSpellcheckSuggestOut; waitForEnd: true }
    onExited: function(exitCode) {
      root.evalSuggestions = Spellcheck.parseSuggestOutput(evalSpellcheckSuggestOut.text)
      root.evalSuggestBusy = false
    }
  }

  // Replaces every occurrence of `word` in the appréciation text with
  // `replacement`. Uses the exact spans from the tokenize() pass that
  // flagged it rather than a \b regex — plain JS \b treats accented French
  // letters as non-word characters, which would silently mis-split a word
  // like "récolte" right after the "é".
  function applyEvalSuggestion(word, replacement) {
    var text = evaluationAppreciationField.text
    var tokens = Spellcheck.tokenize(text)
    var out = ""
    var last = 0
    tokens.forEach(function(t) {
      if (t.word === word) {
        out += text.slice(last, t.start) + replacement
        last = t.end
      }
    })
    out += text.slice(last)
    evaluationAppreciationField.text = out
  }

  // The appréciation/note fields (declared in the tab UI below) aren't
  // bound to the model — binding TextArea.text straight to a function of
  // root.classes would fight the user's cursor on every keystroke, since
  // persisting would re-trigger that binding. Instead they're loaded
  // imperatively on student/grid switch (loadEvaluationFields) and written
  // back debounced (queueEvaluationFieldsPersist), flushed immediately
  // before any switch that would otherwise discard a pending edit
  // (flushEvaluationFieldsIfPending).
  // Guards the two onTextChanged handlers below against the programmatic
  // assignment in loadEvaluationFields itself — without it, every student/
  // grid switch would queue a pointless re-save (and re-sync) of the value
  // that was just loaded, unchanged.
  property bool _evalFieldsLoading: false

  function loadEvaluationFields() {
    root._evalFieldsLoading = true
    evaluationIntituleField.text = root.evaluationIntitule()
    var entry = root.evaluationGridEntry()
    root.evalMisspelledWords = []
    root.evalSuggestWord = ""
    root.evalSuggestions = []
    evaluationAppreciationField.text = entry ? entry.appreciation : ""
    evaluationDicteeField.text = entry ? (entry.dictee || "") : ""
    evaluationRemediationField.text = entry ? (entry.remediation || "") : ""
    root.evalCheckResult = ""
    root.evalCheckError = ""
    root._evalFieldsLoading = false
  }

  function queueEvaluationFieldsPersist() {
    if (root._evalFieldsLoading) return
    evalFieldsDebounceTimer.restart()
  }

  function flushEvaluationFieldsIfPending() {
    if (!evalFieldsDebounceTimer.running) return
    evalFieldsDebounceTimer.stop()
    root.persistEvaluationFields()
  }

  // Writes all three live fields at once (intitulé always, appreciation/
  // note only if a student is selected) — a no-op field is just written
  // back unchanged, simpler than tracking which one actually changed.
  function persistEvaluationFields() {
    var cls = root.activeClass()
    if (!cls || !root.evaluationGridId) return

    var intitule = evaluationIntituleField.text
    var intitules = {}
    var existingIntitules = cls.competencyIntitules || {}
    Object.keys(existingIntitules).forEach(function(gid) { intitules[gid] = existingIntitules[gid] })
    if (intitule) intitules[root.evaluationGridId] = intitule
    else delete intitules[root.evaluationGridId]

    var updatedStudents = cls.students
    if (root.evaluationStudentId) {
      var appreciation = evaluationAppreciationField.text
      // note is no longer stored — always the live sum of checks × weights
      // now, see evaluationComputedNote(). annotationsPositif/Negatif are
      // no longer editable (their fields + the generator they fed were
      // removed 2026-10-08) but _makeEvalEntry() still carries forward
      // whatever a student's entry already has, so old annotation text
      // from before the removal isn't silently dropped on the next save.
      var entry = root._makeEvalEntry(root.evaluationGridEntry())
      entry.appreciation = appreciation
      entry.dictee = evaluationDicteeField.text
      entry.remediation = evaluationRemediationField.text
      updatedStudents = root._evalWriteEntry(cls.students, entry)
    }

    root._commitEvalStudents(cls, updatedStudents, intitules)
  }

  Timer { id: evalFieldsDebounceTimer; interval: 600; repeat: false; onTriggered: root.persistEvaluationFields() }

  // ---- "Mode dictée" (Gabriel, 2026-12-06) --------------------------------
  //
  // Gabriel reads a copy in one go and comments it aloud; GH Classes drives
  // Voxtype itself (`voxtype record start --file=…`), so the text lands in
  // this copy's transcript whatever window has the focus. Each take is
  // APPENDED to the transcript: one long take (mode A) or one take per
  // remark (mode B) both work, the transcript just grows. Where dictating
  // isn't possible (X13, shared workroom), he types his remarks in the
  // same transcript field instead.
  //
  // "🧠 Analyser la dictée" then makes ONE headless call
  // (DicteePromptBuilder.js) that proposes a level per criterion, an
  // appréciation and exercices de remédiation. Everything is a proposal:
  // - levels: shown in orange in the grid, on top of whatever he already
  //   ticked by hand (never overwritten) — "Valider" applies them, a click
  //   on any cell of the row settles that row;
  // - texts: written straight into the appréciation / remédiation fields
  //   only if those are empty; otherwise shown below them, his own text is
  //   replaced only on "Remplacer".
  // Stored per student/grid entry (Store.js: dictee, remediation,
  // proposal, proposalAt), synced and mirrored to groups like the rest.

  readonly property string dicteeTakePath: root.stateDir + "/.ghclasses-dictee-take.txt"
  property bool voxtypeAvailable: false
  property string dicteeRecState: "" // "" | recording | transcribing
  property bool _dicteeSawActive: false
  property int _dicteeReadAttempts: 0
  property string _dicteeRecStudentId: ""
  property string _dicteeRecGridId: ""
  property string dicteeError: ""
  property bool dicteeExpanded: false

  Process {
    id: voxtypeDetectProc
    running: true
    command: ["sh", "-c", "command -v voxtype >/dev/null 2>&1"]
    onExited: function(exitCode) { root.voxtypeAvailable = exitCode === 0 }
  }

  function startDictee() {
    if (!root.evaluationStudentId || root.dicteeRecState !== "") return
    root.dicteeError = ""
    root._dicteeRecStudentId = root.evaluationStudentId
    root._dicteeRecGridId = root.evaluationGridId
    root._dicteeSawActive = false
    root.dicteeRecState = "recording"
    root.dicteeExpanded = true
    dicteeStartProc.command = ["sh", "-c", "rm -f \"$1\" && voxtype record start --no-osd --file=\"$1\"", "sh", root.dicteeTakePath]
    dicteeStartProc.running = false
    dicteeStartProc.running = true
    dicteePollTimer.restart()
  }

  function stopDictee() {
    if (root.dicteeRecState !== "recording") return
    root.dicteeRecState = "transcribing"
    dicteeControlProc.command = ["voxtype", "record", "stop"]
    dicteeControlProc.running = false
    dicteeControlProc.running = true
  }

  function cancelDictee() {
    if (root.dicteeRecState === "") return
    dicteePollTimer.stop()
    root.dicteeRecState = ""
    dicteeControlProc.command = ["voxtype", "record", "cancel"]
    dicteeControlProc.running = false
    dicteeControlProc.running = true
  }

  Process {
    id: dicteeStartProc
    stderr: StdioCollector { id: dicteeStartErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) return
      dicteePollTimer.stop()
      root.dicteeRecState = ""
      root.dicteeError = "Voxtype n'a pas pu démarrer l'enregistrement (le service voxtype tourne-t-il ?) " + (dicteeStartErr.text || "").trim().slice(0, 300)
    }
  }

  Process { id: dicteeControlProc }

  // Voxtype's own state, polled while a take is in progress: catches the
  // end of the transcription, and a take stopped by Voxtype itself
  // (max_duration_secs reached).
  Timer {
    id: dicteePollTimer
    interval: 700
    repeat: true
    onTriggered: {
      if (root.dicteeRecState === "") { stop(); return }
      if (!dicteeStatusProc.running) dicteeStatusProc.running = true
    }
  }

  Process {
    id: dicteeStatusProc
    command: ["voxtype", "status"]
    stdout: StdioCollector { id: dicteeStatusOut; waitForEnd: true }
    onExited: function(exitCode) {
      if (root.dicteeRecState === "") return
      var st = (dicteeStatusOut.text || "").trim()
      if (st === "recording" || st === "transcribing") {
        root._dicteeSawActive = true
        if (st === "transcribing") root.dicteeRecState = "transcribing"
        return
      }
      if (st === "idle" && root._dicteeSawActive) {
        dicteePollTimer.stop()
        root._dicteeReadAttempts = 0
        dicteeReadProc.running = false
        dicteeReadProc.running = true
      }
    }
  }

  Process {
    id: dicteeReadProc
    command: ["sh", "-c", "cat \"$1\" 2>/dev/null", "sh", root.dicteeTakePath]
    stdout: StdioCollector { id: dicteeReadOut; waitForEnd: true }
    onExited: function(exitCode) {
      var text = (dicteeReadOut.text || "").trim()
      // The file can land a moment after Voxtype reports idle.
      if (!text && root._dicteeReadAttempts < 4) {
        root._dicteeReadAttempts++
        dicteeReadRetryTimer.restart()
        return
      }
      root.dicteeRecState = ""
      if (!text) { root.dicteeError = "Aucun texte reconnu pour cette prise."; return }
      root._appendDictee(root._dicteeRecStudentId, root._dicteeRecGridId, text)
    }
  }

  Timer {
    id: dicteeReadRetryTimer
    interval: 500
    onTriggered: { dicteeReadProc.running = false; dicteeReadProc.running = true }
  }

  // Reads/updates/writes one student's entry on one grid, current or not.
  function _evalUpdateEntryFor(studentId, gridId, mutate) {
    var cls = root.activeClass()
    if (!cls || !studentId || !gridId) return
    var isCurrent = studentId === root.evaluationStudentId && gridId === root.evaluationGridId
    if (isCurrent) root.flushEvaluationFieldsIfPending()
    var entry = root._makeEvalEntry(root._evalEntryOf(root._findStudent(cls, studentId), gridId))
    mutate(entry)
    root._commitEvalStudents(cls, root._evalWriteEntryFor(cls.students, studentId, gridId, entry))
    if (isCurrent) root.loadEvaluationFields()
  }

  function _appendDictee(studentId, gridId, text) {
    root._evalUpdateEntryFor(studentId, gridId, function(entry) {
      entry.dictee = entry.dictee ? entry.dictee.replace(/\s+$/, "") + "\n\n" + text : text
    })
  }

  function dicteeWordCount() {
    var t = String(evaluationDicteeField.text || "").trim()
    return t ? t.split(/\s+/).length : 0
  }

  // ---- analysis ----
  property bool dicteeAnalyzing: false
  property string dicteeAnalyzeError: ""
  property string dicteeAnalyzeInfo: ""
  property string _dicteeAnStudentId: ""
  property string _dicteeAnGridId: ""

  function requestDicteeAnalysis() {
    if (root.dicteeAnalyzing || !root.evaluationStudentId) return
    root.flushEvaluationFieldsIfPending()
    var grid = root.activeEvaluationGrid()
    var transcript = String(evaluationDicteeField.text || "").trim()
    root.dicteeAnalyzeError = ""
    root.dicteeAnalyzeInfo = ""
    if (!grid) return
    if (!transcript) {
      root.dicteeAnalyzeError = "Rien à analyser : dictez (🎙) ou tapez d'abord vos remarques dans la transcription."
      root.dicteeExpanded = true
      return
    }
    var entry = root.evaluationGridEntry()
    var prompt = DicteePromptBuilder.buildDicteePrompt({
      gridName: grid.name,
      rows: grid.rows,
      rubricText: CompetencyGrids.buildGridRubricText(grid),
      checks: (entry && entry.checks) || {},
      transcript: transcript,
      intitule: root.evaluationIntitule()
    })
    root._dicteeAnStudentId = root.evaluationStudentId
    root._dicteeAnGridId = root.evaluationGridId
    root.dicteeAnalyzing = true
    dicteeAnalyzeProc.command = ClaudeRunner.buildCommand(prompt)
    dicteeAnalyzeProc.running = false
    dicteeAnalyzeProc.running = true
  }

  Process {
    id: dicteeAnalyzeProc
    stdout: StdioCollector { id: dicteeAnalyzeOut; waitForEnd: true }
    stderr: StdioCollector { id: dicteeAnalyzeErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.dicteeAnalyzing = false
      if (exitCode !== 0) {
        root.dicteeAnalyzeError = (dicteeAnalyzeErr.text || dicteeAnalyzeOut.text || "Échec de l'analyse.").trim().slice(0, 500)
        return
      }
      var grid = CompetencyGrids.findGrid(root._dicteeAnGridId)
      if (!grid) return
      var parsed = DicteePromptBuilder.parseDicteeOutput(dicteeAnalyzeOut.text || "", grid.rows)
      if (!Object.keys(parsed.checks).length && !parsed.appreciation && !parsed.remediation) {
        root.dicteeAnalyzeError = "Réponse de l'agent illisible : " + (dicteeAnalyzeOut.text || "").trim().slice(0, 300)
        return
      }
      root._applyDicteeResult(root._dicteeAnStudentId, root._dicteeAnGridId, parsed)
    }
  }

  function _applyDicteeResult(studentId, gridId, parsed) {
    var nbChecks = 0
    root._evalUpdateEntryFor(studentId, gridId, function(entry) {
      var proposal = { checks: {}, justifications: {}, appreciation: "", remediation: "" }
      Object.keys(parsed.checks).forEach(function(k) {
        if (entry.checks[k] === parsed.checks[k]) return
        proposal.checks[k] = parsed.checks[k]
        if (parsed.justifications[k]) proposal.justifications[k] = parsed.justifications[k]
        nbChecks++
      })
      ;["appreciation", "remediation"].forEach(function(field) {
        var text = parsed[field]
        if (!text) return
        if (!String(entry[field] || "").trim()) entry[field] = text
        else if (text !== entry[field]) proposal[field] = text
      })
      entry.proposal = proposal
      root._tidyDicteeProposal(entry)
    })
    var studentLabel = studentId === root.evaluationStudentId ? "" : " (" + root._evalGroupLabelOf(root.activeClass(), studentId, gridId) + ")"
    root.dicteeAnalyzeInfo = "Analyse terminée" + studentLabel + " : " + (nbChecks ? nbChecks + " case(s) proposée(s) en orange." : "aucun désaccord avec la grille.")
  }

  // Drops an empty proposal and stamps the change for the sync.
  function _tidyDicteeProposal(entry) {
    var p = entry.proposal
    if (p && !Object.keys(p.checks || {}).length && !p.appreciation && !p.remediation) entry.proposal = null
    entry.proposalAt = new Date().toISOString()
  }

  function evaluationProposal() {
    var entry = root.evaluationGridEntry()
    return (entry && entry.proposal) || null
  }

  // -1 when no pending proposal for this row.
  function evaluationProposedCol(rowIndex) {
    var p = root.evaluationProposal()
    if (!p || !p.checks) return -1
    var v = p.checks[rowIndex]
    return (v === undefined || v === null) ? -1 : v
  }

  function evaluationProposalRows() {
    var p = root.evaluationProposal()
    var grid = root.activeEvaluationGrid()
    if (!p || !grid) return []
    var out = []
    grid.rows.forEach(function(row, idx) {
      var col = p.checks[idx]
      if (col === undefined || col === null) return
      var current = root.evaluationCheckedCol(idx)
      out.push({
        index: idx,
        text: row.text,
        level: CompetencyGrids.COLUMNS[col],
        previous: current === -1 ? "" : CompetencyGrids.COLUMNS[current],
        justification: (p.justifications && p.justifications[idx]) || ""
      })
    })
    return out
  }

  function acceptDicteeChecks() {
    root._evalUpdateEntryFor(root.evaluationStudentId, root.evaluationGridId, function(entry) {
      if (!entry.proposal) return
      Object.keys(entry.proposal.checks).forEach(function(k) { entry.checks[k] = entry.proposal.checks[k] })
      entry.proposal.checks = {}
      entry.proposal.justifications = {}
      root._tidyDicteeProposal(entry)
    })
  }

  function dismissDicteeChecks() {
    root._evalUpdateEntryFor(root.evaluationStudentId, root.evaluationGridId, function(entry) {
      if (!entry.proposal) return
      entry.proposal.checks = {}
      entry.proposal.justifications = {}
      root._tidyDicteeProposal(entry)
    })
  }

  // field: "appreciation" | "remediation"
  function acceptDicteeText(field) {
    root._evalUpdateEntryFor(root.evaluationStudentId, root.evaluationGridId, function(entry) {
      if (!entry.proposal || !entry.proposal[field]) return
      entry[field] = entry.proposal[field]
      entry.proposal[field] = ""
      root._tidyDicteeProposal(entry)
    })
  }

  function dismissDicteeText(field) {
    root._evalUpdateEntryFor(root.evaluationStudentId, root.evaluationGridId, function(entry) {
      if (!entry.proposal) return
      entry.proposal[field] = ""
      root._tidyDicteeProposal(entry)
    })
  }

  readonly property color dicteeProposalColor: "#d98e04"

  // ---- "Commentaires" (Gabriel, 2026-10-08) -------------------------------
  //
  // Added ALONGSIDE the free-text Appréciation above, not replacing it —
  // a transition period: if the reusable-phrase-bank idea proves itself,
  // Appréciation goes away later, but for now both coexist so an
  // in-progress correction using only Appréciation is untouched. Exported
  // merged into that same "Appréciation" section with no visible
  // distinction — see CompetencyGrids.buildTypstBody().
  //
  // Each bullet is { id, text, tag }, stored directly on the student's grid
  // entry (mirrored to a binôme partner the same way checks/appreciation
  // already are, via _evalWriteEntry) — committed immediately on
  // Ajouter/Enregistrer/Insérer, no debounce, same posture as a checkbox
  // click elsewhere in this tab, unlike the free-text fields above.

  function evaluationComments() {
    var entry = root.evaluationGridEntry()
    return (entry && entry.comments) || []
  }

  function _addEvalCommentText(text, tag) {
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId) return
    var entry = root._makeEvalEntry(root.evaluationGridEntry())
    entry.comments = entry.comments.concat([{ id: CommentsBankStore.makeId(), text: text, tag: tag || "" }])
    root._commitEvalStudents(cls, root._evalWriteEntry(cls.students, entry))
  }

  // "➕ Ajouter" — commits the draft as a new bullet for THIS student only,
  // no tag, no bank interaction. The common case: a remark worth keeping
  // for this copy, not necessarily worth remembering for next time.
  function addEvalComment() {
    var text = evaluationCommentDraftField.text.trim()
    if (!text) return
    root._addEvalCommentText(text, "")
    evaluationCommentDraftField.text = ""
  }

  // "✏ Modifier": rewords a comment for THIS copy only; the bank entry it may
  // have come from is untouched. An empty text is ignored.
  function editEvalComment(id, text) {
    var t = String(text || "").trim()
    var cls = root.activeClass()
    if (!t || !cls || !root.evaluationStudentId) return
    var entry = root._makeEvalEntry(root.evaluationGridEntry())
    entry.comments = entry.comments.map(function(c) { return c.id !== id ? c : { id: c.id, text: t, tag: c.tag } })
    root._commitEvalStudents(cls, root._evalWriteEntry(cls.students, entry))
  }

  function removeEvalComment(id) {
    var cls = root.activeClass()
    if (!cls || !root.evaluationStudentId) return
    var entry = root._makeEvalEntry(root.evaluationGridEntry())
    entry.comments = entry.comments.filter(function(c) { return c.id !== id })
    if (entry.deletedComments.indexOf(id) === -1) entry.deletedComments.push(id)
    root._commitEvalStudents(cls, root._evalWriteEntry(cls.students, entry))
  }

  // "💾 Enregistrer dans la banque" — same draft text, but ALSO remembered
  // for reuse on later copies: opens the tag popover, then both banks it
  // (CommentsBankStore, global, own sync) and adds it as a bullet for this
  // student in one action — Gabriel is already using it right now, not
  // just filing it away for later.
  property bool evalCommentTagPopoverOpen: false

  function openEvalCommentTagPopover() {
    if (!evaluationCommentDraftField.text.trim()) return
    root.evalCommentTagPopoverOpen = true
  }
  function cancelEvalCommentTagPopover() { root.evalCommentTagPopoverOpen = false }
  function confirmEvalCommentTag(tag) {
    root.evalCommentTagPopoverOpen = false
    var text = evaluationCommentDraftField.text.trim()
    if (!text) return
    root.upsertEvalCommentToBank(text, tag)
    root._addEvalCommentText(text, tag)
    evaluationCommentDraftField.text = ""
  }

  // "📚 Insérer depuis la banque" — browse/filter by tag or text, click an
  // entry to add it as a new bullet for THIS student (reusing its existing
  // tag, no re-tagging needed).
  property bool evalCommentBankPopoverOpen: false

  function openEvalCommentBankPopover() { root.evalCommentBankPopoverOpen = true }
  function cancelEvalCommentBankPopover() { root.evalCommentBankPopoverOpen = false; root.commentBankTarget = "eval" }
  function insertEvalCommentFromBank(entry) {
    if (root.commentBankTarget === "correction") {
      var ev = root.activeEvaluation()
      var sid = root.competencyGridPopoverStudentId
      if (ev && sid) {
        var cur = CorrectionsStore.studentEntry(ev, sid)
        root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), sid, {
          commentBullets: cur.commentBullets.concat([{ id: CommentsBankStore.makeId(), text: entry.text, tag: entry.tag, bankId: entry.id, isNew: false }])
        })
      }
      root.commentBankTarget = "eval"
    } else {
      root._addEvalCommentText(entry.text, entry.tag)
    }
    root.evalCommentBankPopoverOpen = false
  }

  function selectEvaluationStudent(id) {
    root.flushEvaluationFieldsIfPending()
    root.evaluationStudentId = id
    root.dicteeAnalyzeInfo = ""
    root.dicteeAnalyzeError = ""
    root.dicteeError = ""
    root.loadEvaluationFields()
  }

  function selectEvaluationGrid(id) {
    root.flushEvaluationFieldsIfPending()
    root.evaluationGridId = id
    root.loadEvaluationFields()
  }

  // Reads the live fields directly rather than the (possibly not-yet-
  // debounced) stored value, so Copier/Exporter always reflect exactly
  // what's on screen.
  function buildEvaluationTypst() {
    var cls = root.activeClass()
    var grid = root.activeEvaluationGrid()
    var student = root.evaluationStudent()
    if (!cls || !grid || !student) return ""
    var entry = (student.competencyGrids && student.competencyGrids[grid.id]) || {}
    var payload = {
      checks: entry.checks || {},
      appreciation: evaluationAppreciationField.text,
      comments: entry.comments || [],
      note: root.evaluationComputedNote(),
      noteBase: root.evaluationTiersTemps() ? root.evaluationBaseNote() : ""
    }
    return CompetencyGrids.buildTypstSource(root.evaluationStudentsLabel(), cls.name, grid, payload, evaluationIntituleField.text, root.evaluationBaremeTotal())
  }

  // Same payload as buildEvaluationTypst(), plain markdown instead of
  // Typst (Gabriel, 2026-10-01) — for pasting somewhere that doesn't read
  // Typst (ex. École Directe, a markdown-only destination like the
  // Groupes tab's own "📋 Copier en markdown").
  function buildEvaluationMarkdown() {
    var cls = root.activeClass()
    var grid = root.activeEvaluationGrid()
    var student = root.evaluationStudent()
    if (!cls || !grid || !student) return ""
    var entry = (student.competencyGrids && student.competencyGrids[grid.id]) || {}
    var payload = {
      checks: entry.checks || {},
      appreciation: evaluationAppreciationField.text,
      comments: entry.comments || [],
      note: root.evaluationComputedNote(),
      noteBase: root.evaluationTiersTemps() ? root.evaluationBaseNote() : ""
    }
    return CompetencyGrids.buildMarkdownSource(root.evaluationStudentsLabel(), cls.name, grid, payload, evaluationIntituleField.text, root.evaluationBaremeTotal())
  }

  // "✓ Vérifier l'orthographe et la syntaxe" — a check ONLY of what Gabriel
  // himself already wrote/generated in the Appréciation field, fully
  // grounded (the text to review IS the whole input), no invention
  // possible by construction. Read-only report, never rewrites the field
  // itself — he decides what to fix (or uses "✅ Appliquer les
  // corrections" below).
  property bool evalCheckingAppreciation: false
  property string evalCheckResult: ""
  property string evalCheckError: ""

  function requestCheckAppreciation() {
    var text = evaluationAppreciationField.text
    if (!String(text || "").trim()) return
    var prompt = PromptBuilder.buildAppreciationCheckPrompt(text)
    root.evalCheckingAppreciation = true
    root.evalCheckError = ""
    root.evalCheckResult = ""
    evalCheckProc.command = ClaudeRunner.buildCommand(prompt)
    evalCheckProc.running = false
    evalCheckProc.running = true
  }

  Process {
    id: evalCheckProc
    stdout: StdioCollector { id: evalCheckOut; waitForEnd: true }
    stderr: StdioCollector { id: evalCheckErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.evalCheckingAppreciation = false
      if (exitCode !== 0) {
        root.evalCheckError = (evalCheckErr.text || "Échec de la vérification.").slice(0, 500)
        return
      }
      root.evalCheckResult = (evalCheckOut.text || "").trim()
    }
  }

  // "✅ Appliquer les corrections" (Gabriel, 2026-10-02) — a second, separate
  // call, constrained to the specific faults evalCheckResult already named
  // (passed in verbatim, see buildAppreciationApplyFixesPrompt), not a
  // fresh unconstrained rewrite. Overwrites the Appréciation field directly
  // on success, same low-friction convention as "Régénérer l'appréciation"
  // elsewhere in this file (no confirm dialog — this is draft text Gabriel
  // is actively editing, not a destructive delete).
  property bool evalApplyingFixes: false
  property string evalApplyFixesError: ""

  function requestApplyAppreciationFixes() {
    var text = evaluationAppreciationField.text
    if (!String(text || "").trim() || !root.evalCheckResult || root.evalCheckResult === "RAS") return
    var prompt = PromptBuilder.buildAppreciationApplyFixesPrompt(text, root.evalCheckResult)
    root.evalApplyingFixes = true
    root.evalApplyFixesError = ""
    evalApplyFixesProc.command = ClaudeRunner.buildCommand(prompt)
    evalApplyFixesProc.running = false
    evalApplyFixesProc.running = true
  }

  Process {
    id: evalApplyFixesProc
    stdout: StdioCollector { id: evalApplyFixesOut; waitForEnd: true }
    stderr: StdioCollector { id: evalApplyFixesErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.evalApplyingFixes = false
      if (exitCode !== 0) {
        root.evalApplyFixesError = (evalApplyFixesErr.text || "Échec de l'application des corrections.").slice(0, 500)
        return
      }
      var result = (evalApplyFixesOut.text || "").trim()
      if (result) evaluationAppreciationField.text = result
      // The report just got applied (or Gabriel can re-check to confirm) —
      // clear it so a stale report can't be re-applied a second time.
      root.evalCheckResult = ""
    }
  }

  property string evalCopyFeedback: ""

  function copyEvaluationTypst() {
    var src = root.buildEvaluationTypst()
    if (!src) return
    evalCopyProc.command = ["wl-copy", src]
    evalCopyProc.running = false
    evalCopyProc.running = true
  }

  // Shares evalCopyProc/evalCopyFeedback with copyEvaluationTypst() above —
  // same clipboard mechanics, just a different source text, no need for a
  // second Process/Timer pair.
  function copyEvaluationMarkdown() {
    var src = root.buildEvaluationMarkdown()
    if (!src) return
    evalCopyProc.command = ["wl-copy", src]
    evalCopyProc.running = false
    evalCopyProc.running = true
  }

  Process {
    id: evalCopyProc
    onExited: function(exitCode) {
      root.evalCopyFeedback = exitCode === 0 ? "Copié !" : "Échec de la copie."
      evalCopyFeedbackTimer.restart()
    }
  }
  Timer { id: evalCopyFeedbackTimer; interval: 2000; repeat: false; onTriggered: root.evalCopyFeedback = "" }

  property string evalPdfExportError: ""
  property string evalPdfExportedPath: ""
  property string _pendingEvalPdfPath: ""
  readonly property string evalExportSrcPath: root.stateDir + "/.ghclasses-eval-export.typ"

  function exportEvaluationPdf() {
    var student = root.evaluationStudent()
    if (!student) return
    root.pathBarMode = "exportEvalPdf"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    var groupNames = root.evaluationGroupIds().map(function(m) { return "-" + root.slugify(Store.studentLabel(root._findStudent(root.activeClass(), m))) }).join("")
    pathBarField.text = root.homeDir + "/Downloads/eval-" + root.slugify(Store.studentLabel(student)) + groupNames + "-" + ts + ".pdf"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  // Same no-op-write guard as GH Typst's own spellcheck FileViews (see
  // this file's evalSpellcheckWordsFile/evalSpellcheckSuggestFile): unlike
  // statsExportFile (a fresh timestamped path every export, so always
  // "new" as far as FileView is concerned), evalExportSrcFile reuses ONE
  // fixed scratch path forever. Re-exporting a student without changing
  // anything since the last export writes byte-identical content, which
  // FileView never reports via onSaved — the compile step this depends on
  // would then just silently never run, with the button appearing to do
  // nothing. Confirmed bug in this exact shape, not a hypothetical: this
  // is what broke "Exporter en PDF" for Gabriel after a shell restart.
  property string _evalExportLastSrc: ""

  function startEvalPdfExport(destPath) {
    var src = root.buildEvaluationTypst()
    if (!src) return
    root.evalPdfExportError = ""
    root.evalPdfExportedPath = ""
    root._pendingEvalPdfPath = destPath
    if (src === root._evalExportLastSrc) {
      root._startEvalPdfCompile()
    } else {
      root._evalExportLastSrc = src
      evalExportSrcFile.setText(src)
    }
  }

  function _startEvalPdfCompile() {
    evalPdfCompileProc.command = ["typst", "compile", root.evalExportSrcPath, root._pendingEvalPdfPath]
    evalPdfCompileProc.running = false
    evalPdfCompileProc.running = true
  }

  FileView {
    id: evalExportSrcFile
    path: root.evalExportSrcPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startEvalPdfCompile()
  }

  Process {
    id: evalPdfCompileProc
    stderr: StdioCollector { id: evalPdfCompileErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.evalPdfExportError = (evalPdfCompileErr.text || "Échec de l'export PDF.").slice(0, 500)
        return
      }
      root.evalPdfExportedPath = root._pendingEvalPdfPath
    }
  }

  // "📊 Exporter la classe (.csv)" (Gabriel, 2026-10-07): one row per
  // evaluation unit on the CURRENT grid — a binôme collapses to one row,
  // both names in the same cell, same dedup as the "Élève" dropdown (see
  // evaluationStudentListOptions()) — so he can hand the whole class's
  // grades to OnlyOffice without opening every PDF one by one.
  // Semicolon-delimited, quoted fields, same French-locale convention as
  // Draw.statsCsv().
  function buildEvaluationGradesCsv() {
    var cls = root.activeClass()
    var grid = root.activeEvaluationGrid()
    if (!cls || !grid) return ""
    var gridId = root.evaluationGridId
    var weights = root.evaluationWeights()
    var intitule = evaluationIntituleField.text.trim()
    var sorted = cls.students.slice().sort(function(a, b) { return a.nom.localeCompare(b.nom) })
    var seen = {}
    var lines = ["Devoir;Classe;Élève(s);Note;1/3 temps"]
    sorted.forEach(function(s) {
      if (seen[s.id]) return
      seen[s.id] = true
      root._evalGroupIdsOf(cls, s.id, gridId).forEach(function(m) { seen[m] = true })
      var label = root._evalGroupLabelOf(cls, s.id, gridId)
      var entry = root._evalEntryOf(s, gridId)
      var note = (entry && entry.absent) ? "ABS" : root.evalNoteOf(grid, entry, weights)
      var tiers = (entry && entry.tiersTemps && !entry.absent) ? "oui" : ""
      lines.push([Draw.csvField(intitule), Draw.csvField(cls.name), Draw.csvField(label), Draw.csvField(note), Draw.csvField(tiers)].join(";"))
    })
    return lines.join("\n") + "\n"
  }

  property string evalGradesCsvExportedPath: ""

  function exportEvaluationGradesCsv() {
    var cls = root.activeClass()
    var grid = root.activeEvaluationGrid()
    if (!cls || !grid) return
    root.pathBarMode = "exportEvalGradesCsv"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/notes-" + root.slugify(cls.name) + "-" + root.slugify(grid.name) + "-" + ts + ".csv"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  function startEvalGradesCsvExport(destPath) {
    root.evalGradesCsvExportedPath = ""
    evalGradesCsvExportFile.path = destPath
    var csv = root.buildEvaluationGradesCsv()
    Qt.callLater(function() { evalGradesCsvExportFile.setText(csv) })
  }

  FileView {
    id: evalGradesCsvExportFile
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root.evalGradesCsvExportedPath = evalGradesCsvExportFile.path
  }

  // "📑 Exporter toutes les fiches corrigées (.pdf)" (Gabriel, 2026-10-08):
  // one combined PDF, one grid per page, for every "corrigé" student/binôme
  // on the CURRENT grid — same done-ness test (evaluationStudentDone()) and
  // same binôme dedup (evaluationStudentListOptions()) as the "Élève"
  // dropdown, so a student with no check anywhere (absent) is simply left
  // out rather than printed with a blank grid.
  function buildClassEvaluationGradesTypst() {
    var cls = root.activeClass()
    var grid = root.activeEvaluationGrid()
    if (!cls || !grid) return ""
    var gridId = root.evaluationGridId
    var weights = root.evaluationWeights()
    var baremeTotal = root.evaluationBaremeTotal()
    var intitule = evaluationIntituleField.text.trim()
    var sorted = cls.students.slice().sort(function(a, b) { return a.nom.localeCompare(b.nom) })
    var seen = {}
    var entries = []
    sorted.forEach(function(s) {
      if (seen[s.id]) return
      seen[s.id] = true
      root._evalGroupIdsOf(cls, s.id, gridId).forEach(function(m) { seen[m] = true })
      if (root.evaluationStudentAbsent(s) || !root.evaluationStudentDone(s)) return
      var label = root._evalGroupLabelOf(cls, s.id, gridId)
      var entry = root._evalEntryOf(s, gridId)
      var note = root.evalNoteOf(grid, entry, weights)
      entries.push({ studentLabel: label, payload: { checks: entry ? entry.checks : {}, appreciation: entry ? entry.appreciation : "", comments: entry ? (entry.comments || []) : [], note: note, noteBase: root.evalNoteBaseOf(grid, entry, weights) } })
    })
    if (!entries.length) return ""
    return CompetencyGrids.buildClassEvaluationTypst(cls.name, grid, intitule, baremeTotal, entries)
  }

  property string classEvalPdfExportError: ""
  property string classEvalPdfExportedPath: ""
  property string _pendingClassEvalPdfPath: ""
  property string _classEvalExportLastSrc: ""
  readonly property string classEvalExportSrcPath: root.stateDir + "/.ghclasses-class-eval-export.typ"

  function exportClassEvaluationPdf() {
    var cls = root.activeClass()
    var grid = root.activeEvaluationGrid()
    if (!cls || !grid) return
    root.pathBarMode = "exportClassEvalPdf"
    var ts = Qt.formatDateTime(new Date(), "yyyyMMdd-HHmmss")
    pathBarField.text = root.homeDir + "/Downloads/fiches-" + root.slugify(cls.name) + "-" + root.slugify(grid.name) + "-" + ts + ".pdf"
    Qt.callLater(function() { pathBarField.forceActiveFocus() })
  }

  // Same no-op-write guard as evalExportSrcFile above (see its own comment)
  // — a fixed scratch path, so re-exporting with byte-identical content
  // would otherwise never fire FileView's onSaved.
  function startClassEvalPdfExport(destPath) {
    var src = root.buildClassEvaluationGradesTypst()
    if (!src) return
    root.classEvalPdfExportError = ""
    root.classEvalPdfExportedPath = ""
    root._pendingClassEvalPdfPath = destPath
    if (src === root._classEvalExportLastSrc) {
      root._startClassEvalPdfCompile()
    } else {
      root._classEvalExportLastSrc = src
      classEvalExportSrcFile.setText(src)
    }
  }

  function _startClassEvalPdfCompile() {
    classEvalPdfCompileProc.command = ["typst", "compile", root.classEvalExportSrcPath, root._pendingClassEvalPdfPath]
    classEvalPdfCompileProc.running = false
    classEvalPdfCompileProc.running = true
  }

  FileView {
    id: classEvalExportSrcFile
    path: root.classEvalExportSrcPath
    watchChanges: false
    atomicWrites: true
    printErrors: false
    onSaved: root._startClassEvalPdfCompile()
  }

  Process {
    id: classEvalPdfCompileProc
    stderr: StdioCollector { id: classEvalPdfCompileErr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.classEvalPdfExportError = (classEvalPdfCompileErr.text || "Échec de l'export PDF.").slice(0, 500)
        return
      }
      root.classEvalPdfExportedPath = root._pendingClassEvalPdfPath
    }
  }

  // ---- feature 5: assistant de correction ------------------------------------
  //
  // Gabriel, 2026-10-02: a support tool, deliberately NOT an auto-correction
  // pipeline — no grade, no appréciation, just countable/structural
  // observations on one copy at a time, read-only (never writes a file),
  // each "élément de repérage" independently optional. Ephemeral, like GH
  // Grilles' own in-progress grid: nothing here is persisted to disk.

  property string assistantCopyPath: ""
  property bool assistantCheckFautes: true
  property bool assistantCheckPlan: true
  property bool assistantCheckMiseEnPage: true
  property bool assistantCheckIntroConclusion: true
  property bool assistantRunning: false
  property string assistantError: ""
  property string assistantResult: ""
  property string assistantCopyFeedback: ""

  function requestRunCorrectionAssistant() {
    var path = root.expandHome(root.assistantCopyPath)
    var items = {
      fautes: root.assistantCheckFautes,
      plan: root.assistantCheckPlan,
      miseEnPage: root.assistantCheckMiseEnPage,
      introConclusion: root.assistantCheckIntroConclusion
    }
    if (!path) { root.assistantError = "Indiquez le chemin de la copie à analyser."; return }
    if (!items.fautes && !items.plan && !items.miseEnPage && !items.introConclusion) {
      root.assistantError = "Cochez au moins un élément de repérage."
      return
    }
    root.assistantRunning = true
    root.assistantError = ""
    root.assistantResult = ""
    var prompt = CorrectionAssistantPromptBuilder.build(path, items)
    assistantProc.command = ClaudeRunner.buildCheckCommand(prompt)
    assistantProc.running = false
    assistantProc.running = true
  }

  Process {
    id: assistantProc
    stdout: StdioCollector { id: assistantOut; waitForEnd: true }
    stderr: StdioCollector { id: assistantErr; waitForEnd: true }
    onExited: function(exitCode) {
      root.assistantRunning = false
      if (exitCode !== 0) {
        root.assistantError = (assistantErr.text || "Échec de l'analyse.").slice(0, 500)
        return
      }
      root.assistantResult = (assistantOut.text || "").trim()
    }
  }

  function copyAssistantResult() {
    if (!root.assistantResult) return
    assistantCopyProc.command = ["wl-copy", root.assistantResult]
    assistantCopyProc.running = false
    assistantCopyProc.running = true
  }

  Process {
    id: assistantCopyProc
    onExited: function(exitCode) {
      root.assistantCopyFeedback = exitCode === 0 ? "Copié !" : "Échec de la copie."
      assistantCopyFeedbackTimer.restart()
    }
  }
  Timer { id: assistantCopyFeedbackTimer; interval: 2000; repeat: false; onTriggered: root.assistantCopyFeedback = "" }

  // ---------------------------------------------------------------- window

  FloatingWindow {
    id: window
    title: "GH Classes"
    color: root.background
    implicitWidth: Style.space(820)
    implicitHeight: Style.space(780)
    minimumSize: Qt.size(Style.space(680), Style.space(600))
    visible: false

    onVisibleChanged: {
      if (!visible && !root.closingFromHost && root.shell && typeof root.shell.hide === "function")
        root.shell.hide("io.github.gabrielharfield.ghclasses")
    }

    FocusScope {
      id: focusScope
      anchors.fill: parent
      focus: true

      PanelKeyCatcher {
        id: keyCatcher
        anchors.fill: parent
        blocked: methodeField.activeFocus || contenuField.activeFocus || expressionField.activeFocus
          || root.bulletinFocusOwner !== ""
          || correctionTitleField.activeFocus || correctionFolderField.activeFocus
          || evalTemplateSaveField.activeFocus
          || methodeCritereField.activeFocus || contenuCritereField.activeFocus || langueCritereField.activeFocus
          || correctionComplementsField.activeFocus
          || evaluationIntituleField.activeFocus || evaluationAppreciationField.activeFocus
          || evaluationCommentDraftField.activeFocus
          || root.classSettingsOpen || root.incompatOpen || root.drawExclusionOpen || root.groupExclusionOpen || root.pathBarMode !== ""
          || root.deleteClassPendingId !== "" || root.resetDrawsConfirmOpen || root.syncSettingsOpen
          || root.correctionReplaceConfirmOpen || root.archivesPopoverOpen
          || root.correctionConsignesOverwriteConfirmOpen
          || root.correctionWritingPopoverOpen
          || root.correctionLogPopoverStudentId !== ""
          || root.resetEvaluationStudentConfirmOpen || root.resetEvaluationClassConfirmOpen
          || root.evaluationPairPendingId !== ""
          || root.evalCommentTagPopoverOpen || root.evalCommentBankPopoverOpen
        onCloseRequested: root.requestClose()

        ScrollView {
          id: scrollArea
          anchors.fill: parent
          anchors.margins: Style.space(18)
          clip: true
          ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

          // Gabriel, 2026-10-02: panel-wide zoom via a scale transform
          // rather than multiplying every font.pixelSize in this file
          // (thousands of them) — zoomWrapper reports the REAL scaled
          // size to the ScrollView/Flickable (contentColumn.width/height
          // × uiZoom), so scrolling reaches the whole content with no
          // clipping; contentColumn's own layout width is pre-divided by
          // uiZoom so, once visually scaled back up, it still exactly
          // fills the viewport at any zoom level.
          Item {
            id: zoomWrapper
            width: contentColumn.width * root.uiZoom
            height: contentColumn.height * root.uiZoom
            // ScrollView sizes its scrollable range from the content
            // item's implicitWidth/implicitHeight, not width/height — a
            // plain Item never derives one from the other, so without
            // this the Flickable's contentHeight stayed stuck at 0 and
            // only long tabs (Corrections) exposed the missing scroll.
            implicitWidth: width
            implicitHeight: height

          Column {
            id: contentColumn
            width: scrollArea.availableWidth / root.uiZoom
            scale: root.uiZoom
            transformOrigin: Item.TopLeft
            spacing: Style.spacing.huge

            // ---------------------------------------------------- header

            Item {
              width: parent.width
              height: Math.max(titleText.implicitHeight, settingsButton.implicitHeight, syncButton.implicitHeight, zoomControls.implicitHeight)

              Text {
                id: titleText
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: "GH Classes"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.heading
                font.bold: true
              }

              Button {
                id: settingsButton
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: "⚙ Paramètres"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                onClicked: root.openClassSettings()
              }

              // Gabriel, 2026-10-02: whole-panel zoom, same idea as GH
              // Typst's editor zoom but applied to all of GH Classes (not
              // one editor pane) — see uiZoom/setUiZoom() and zoomWrapper
              // further down.
              Row {
                id: zoomControls
                anchors.right: syncButton.left
                anchors.rightMargin: Style.spacing.controlGap
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.spacing.xs

                Button {
                  text: "−"
                  bordered: true
                  foreground: root.foreground
                  accent: root.accent
                  onClicked: root.setUiZoom(root.uiZoom - 0.1)
                }
                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(44)
                  horizontalAlignment: Text.AlignHCenter
                  text: Math.round(root.uiZoom * 100) + "%"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                }
                Button {
                  text: "+"
                  bordered: true
                  foreground: root.foreground
                  accent: root.accent
                  onClicked: root.setUiZoom(root.uiZoom + 0.1)
                }
              }

              Button {
                id: syncButton
                anchors.right: settingsButton.left
                anchors.rightMargin: Style.spacing.controlGap
                anchors.verticalCenter: parent.verticalCenter
                text: "🔄 Synchro"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                tooltipText: (root.syncDir !== "" ? ("Synchronisée vers : " + root.syncDir) : "Synchronisation désactivée") + " · Agent par défaut : " + (root.agentPath || "non configuré")
                onClicked: root.openSyncSettings()
              }
            }

            PanelSeparator { foreground: root.foreground; width: parent.width }

            // -------------------------------------------------- class tabs

            ButtonGroup {
              visible: root.classes.length > 0
              width: parent.width
              options: root.classes.map(function(c) { return { value: c.id, label: c.name } })
              value: root.activeClass() ? root.activeClass().id : ""
              foreground: root.foreground
              background: root.background
              accent: root.accent
              fontFamily: root.fontFamily
              onChanged: function(value) { root.selectClass(value) }
            }

            Column {
              visible: root.classes.length === 0
              width: parent.width
              spacing: Style.spacing.sm

              Text {
                text: "Aucune classe pour le moment."
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
              }
              Text {
                width: parent.width
                text: "Créez votre première classe depuis les Paramètres : donnez-lui un nom et joignez un fichier .md listant vos élèves (une ligne par élève, \"NOM Prénom\")."
                color: Qt.darker(root.foreground, 1.4)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WordWrap
              }
              Button {
                text: "⚙ Créer une classe"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                onClicked: root.openClassSettings()
              }
            }

            // ----------------------------------------------- feature tabs

            Column {
              visible: root.classes.length > 0
              width: parent.width
              spacing: Style.spacing.huge

              ButtonGroup {
                width: parent.width
                options: [
                  { value: "tirage", label: "🎲 Tirage au sort" },
                  { value: "groupes", label: "👥 Groupes" },
                  { value: "appreciations", label: "✍ Appréciations" },
                  { value: "corrections", label: "📝 Corrections" },
                  { value: "evaluation", label: "📋 Eval. Compétences" },
                  { value: "assistant", label: "🔎 Assistant de correction" },
                  { value: "questionnaire", label: "🧾 Questionnaire" },
                  { value: "exercices", label: "📚 Exercices" }
                ]
                value: root.activeFeatureTab
                foreground: root.foreground
                background: root.background
                accent: root.accent
                fontFamily: root.fontFamily
                onChanged: function(value) { root.activeFeatureTab = value }
              }

              PanelSeparator { foreground: root.foreground; width: parent.width }

              // Shared path-entry bar for any tab's "export to a path"
              // action (root.pathBarMode selects which one) — one TextField
              // reused across tabs rather than duplicated per tab.
              Column {
                visible: root.pathBarMode !== ""
                width: parent.width
                spacing: Style.spacing.sm

                Text {
                  text: root.pathBarMode === "exportEvalPdf" ? "Exporter la grille (.pdf) vers :"
                    : root.pathBarMode === "exportCompetencyPdf" ? "Exporter la fiche (.pdf) vers :"
                    : root.pathBarMode === "exportEvalGradesCsv" ? "Exporter les notes de la classe (.csv) vers :"
                    : root.pathBarMode === "exportClassEvalPdf" ? "Exporter les fiches corrigées (.pdf) vers :"
                    : root.pathBarMode === "exportQuestionnaireCsv" ? "Exporter les notes du questionnaire (.csv) vers :"
                    : root.pathBarMode === "exportBulletinCsv" ? "Exporter les appréciations (.csv) vers :"
                    : root.pathBarMode === "exportQuestionnaireClassPdf" ? "Exporter toutes les grilles corrigées (.pdf) vers :"
                    : root.pathBarMode === "exportCompetencyCsv" ? "Exporter les notes (.csv) vers :"
                    : root.pathBarMode === "exportCompetencyClassPdf" ? "Exporter toutes les grilles corrigées (.pdf) vers :"
                    : root.pathBarMode === "exportCompetencyReportPdf" ? "Enregistrer le rapport de correction (.pdf) vers :"
                    : root.pathBarMode === "exportStudentReportPdf" ? "Enregistrer le bilan élèves / familles (.pdf) vers :"
                    : "Exporter les statistiques (.csv) vers :"
                  color: Qt.darker(root.foreground, 1.4)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }

                Item {
                  width: parent.width
                  height: Math.max(pathBarField.implicitHeight, pathBarButtons.implicitHeight)

                  Row {
                    id: pathBarButtons
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.spacing.controlGap

                    Button {
                      text: "Confirmer"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.confirmPathEntry()
                    }
                    Button {
                      text: "Annuler"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.cancelPathEntry()
                    }
                  }

                  TextField {
                    id: pathBarField
                    anchors.left: parent.left
                    anchors.right: pathBarButtons.left
                    anchors.rightMargin: Style.spacing.controlGap
                    anchors.verticalCenter: parent.verticalCenter
                    focus: root.pathBarMode !== ""
                    foreground: root.foreground
                    accent: root.accent
                    Keys.onReturnPressed: root.confirmPathEntry()
                    Keys.onEnterPressed: root.confirmPathEntry()
                    Keys.onEscapePressed: root.cancelPathEntry()
                  }
                }
              }

              // Feedback for the Compétences popover's own PDF export — kept
              // top-level (not inside the "corrections" tab's own Column)
              // since the popover closes before the path bar above appears,
              // and Gabriel may have switched tabs by the time the compile
              // finishes.
              Text {
                visible: root.competencyPdfExportedPath !== ""
                width: parent.width
                text: "Fiche exportée : " + root.competencyPdfExportedPath
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.competencyPdfExportError !== ""
                width: parent.width
                text: root.competencyPdfExportError
                color: Color.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
              }

              // Même raison d'être au même endroit : l'export de la
              // grille d'un questionnaire ferme lui aussi son popover
              // avant d'ouvrir la barre de chemin.
              Text {
                visible: root.questionnairePdfExportedPath !== ""
                width: parent.width
                text: "Grille exportée : " + root.questionnairePdfExportedPath
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.questionnairePdfExportError !== ""
                width: parent.width
                text: root.questionnairePdfExportError
                color: Color.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
              }

              Text {
                visible: root.questionnaireCsvExportedPath !== ""
                width: parent.width
                text: "Notes exportées : " + root.questionnaireCsvExportedPath
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.questionnaireClassPdfExportedPath !== ""
                width: parent.width
                text: "Grilles exportées : " + root.questionnaireClassPdfExportedPath
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.competencyCsvExportedPath !== ""
                width: parent.width
                text: "Notes exportées : " + root.competencyCsvExportedPath
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.competencyClassPdfExportedPath !== ""
                width: parent.width
                text: "Grilles exportées : " + root.competencyClassPdfExportedPath
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.reportProgress !== ""
                width: parent.width
                text: root.reportProgress
                color: Qt.darker(root.foreground, 1.3)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.reportPdfExportedPath !== ""
                width: parent.width
                text: "Rapport exporté : " + root.reportPdfExportedPath
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.reportError !== ""
                width: parent.width
                text: root.reportError
                color: Color.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
              }

              Text {
                visible: root.competencyClassPdfExportError !== ""
                width: parent.width
                text: root.competencyClassPdfExportError
                color: Color.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WrapAnywhere
                textFormat: Text.PlainText
              }

              Text {
                visible: root.questionnaireClassPdfExportError !== ""
                width: parent.width
                text: root.questionnaireClassPdfExportError
                color: Color.urgent
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
              }

              // ===================================================== tirage

              Column {
                visible: root.activeFeatureTab === "tirage"
                width: parent.width
                spacing: Style.spacing.huge

                Text {
                  visible: root.activeClass() && root.activeClass().students.length === 0
                  width: parent.width
                  text: "Cette classe n'a aucun élève."
                  color: Color.urgent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }

                Flow {
                  width: parent.width
                  spacing: Style.spacing.controlGap

                  Button {
                    text: "🎲 Tirer au sort"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.performDraw()
                  }
                  Button {
                    text: "🚫 Exclure du tirage"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.openDrawExclusion()
                  }
                  Button {
                    text: "📊 Statistiques (.csv)"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.exportStats()
                  }
                  Button {
                    text: "♻ Réinitialiser les tirages"
                    bordered: true
                    foreground: root.foreground
                    accent: Color.urgent
                    onClicked: root.requestResetDraws()
                  }
                }

                Text {
                  visible: root.activeClass() && root.activeClass().lastResetAt !== ""
                  width: parent.width
                  text: "Dernier reset le " + (root.activeClass() ? Qt.formatDateTime(new Date(root.activeClass().lastResetAt), "dd/MM/yyyy à HH:mm") : "")
                  color: Color.urgent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  textFormat: Text.PlainText
                }

                Text {
                  visible: root.statsExportedPath !== ""
                  width: parent.width
                  text: "Statistiques exportées : " + root.statsExportedPath
                  color: root.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WrapAnywhere
                  textFormat: Text.PlainText
                }

                Column {
                  visible: root.lastDraw.length > 0
                  width: parent.width
                  spacing: Style.spacing.sm

                  Text {
                    visible: root.lastDraw.length > 0
                    text: "🥇 " + (root.lastDraw.length > 0 ? Store.studentLabel(root.lastDraw[0]) : "")
                    color: root.accent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.displayLarge
                    font.bold: true
                    textFormat: Text.PlainText
                  }
                  Text {
                    visible: root.lastDraw.length > 1
                    text: "🥈 " + (root.lastDraw.length > 1 ? Store.studentLabel(root.lastDraw[1]) : "")
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                    textFormat: Text.PlainText
                  }
                  Text {
                    visible: root.lastDraw.length > 2
                    text: "🥉 " + (root.lastDraw.length > 2 ? Store.studentLabel(root.lastDraw[2]) : "")
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                    textFormat: Text.PlainText
                  }
                }

                Text {
                  visible: root.lastDraw.length === 0
                  text: "Aucun tirage effectué pour cette classe."
                  color: Qt.darker(root.foreground, 1.5)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }

              }

              // ==================================================== groupes

              Column {
                visible: root.activeFeatureTab === "groupes"
                width: parent.width
                spacing: Style.spacing.huge

                Flow {
                  width: parent.width
                  spacing: Style.spacing.huge

                  Button {
                    text: "⚠ Élèves incompatibles"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.openIncompat()
                  }

                  Button {
                    text: "🚫 Exclure des groupes"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.openGroupExclusion()
                  }

                  NumberField {
                    label: "Nombre de groupes"
                    value: root.groupCount
                    from: 1
                    to: Math.max(1, root.activeClass() ? root.activeClass().students.length : 10)
                    foreground: root.foreground
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onModified: function(value) { root.groupCount = value }
                  }
                }

                Button {
                  text: "🔀 Générer les groupes"
                  bordered: true
                  foreground: root.foreground
                  accent: root.accent
                  onClicked: root.generateGroupsForActiveClass()
                }

                Text {
                  visible: root.lastGroupsUnresolved.length > 0
                  width: parent.width
                  text: "⚠ " + root.lastGroupsUnresolved.length + " incompatibilité(s) n'ont pas pu être respectée(s) avec ce nombre de groupes."
                  color: Color.urgent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                }

                Flow {
                  width: parent.width
                  spacing: Style.spacing.huge

                  Repeater {
                    model: root.lastGroups
                    delegate: Rectangle {
                      required property var modelData
                      required property int index
                      width: Style.space(220)
                      height: groupColumn.implicitHeight + Style.space(24)
                      radius: Style.cornerRadius
                      color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)
                      border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.25)
                      border.width: 1

                      Column {
                        id: groupColumn
                        anchors.fill: parent
                        anchors.margins: Style.space(12)
                        spacing: Style.spacing.xs

                        Text {
                          text: "Groupe " + (index + 1)
                          color: root.accent
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.body
                          font.bold: true
                        }
                        Repeater {
                          model: modelData
                          delegate: Text {
                            required property var modelData
                            text: "• " + Store.studentLabel(modelData)
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.bodySmall
                            wrapMode: Text.WordWrap
                            width: groupColumn.width
                            textFormat: Text.PlainText
                          }
                        }
                      }
                    }
                  }
                }

                Row {
                  visible: root.lastGroups.length > 0
                  spacing: Style.spacing.controlGap

                  Button {
                    text: "📋 Copier"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.copyGroups()
                  }
                  Button {
                    text: "📋 Copier en markdown"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.copyGroupsMarkdown()
                  }
                }

                Text {
                  visible: root.groupsCopyFeedback !== ""
                  text: root.groupsCopyFeedback
                  color: Qt.darker(root.foreground, 1.3)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }
              }

              // ============================================= appréciations

              Column {
                visible: root.activeFeatureTab === "appreciations"
                width: parent.width
                spacing: Style.spacing.huge

                ButtonGroup {
                  options: [{ value: "copies", label: "Copie" }, { value: "bulletin", label: "Bulletin" }]
                  value: root.appreciationMode
                  foreground: root.foreground
                  background: root.background
                  accent: root.accent
                  fontFamily: root.fontFamily
                  onChanged: function(value) { root.appreciationMode = value }
                }

                Dropdown {
                  id: appreciationStudentDropdown
                  visible: root.appreciationMode === "copies"
                  label: "Élève (pour la copie)"
                  options: [{ value: "", label: "— Sélectionner un élève —" }].concat(
                    root.activeClass()
                      ? root.activeClass().students.map(function(s) { return { value: s.id, label: Store.studentLabel(s) } })
                      : []
                  )
                  value: root.appreciationStudentId
                  foreground: root.foreground
                  background: root.background
                  accent: root.accent
                  fontFamily: root.fontFamily
                  onChanged: function(value) { root.appreciationStudentId = value }
                }

                Column {
                  visible: root.appreciationMode === "copies"
                  width: parent.width
                  spacing: Style.spacing.md

                  Column {
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Méthode"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Rectangle {
                      width: parent.width
                      height: Style.space(76)
                      radius: Style.cornerRadius
                      color: Style.normalFillFor(root.foreground, root.accent)
                      border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                      border.width: 1
                      TextArea {
                        id: methodeField
                        anchors.fill: parent
                        anchors.margins: Style.space(6)
                        wrapMode: TextArea.Wrap
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        background: null
                        placeholderText: "Consigne pour la méthode…"
                      }
                    }
                  }

                  Column {
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Contenu"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Rectangle {
                      width: parent.width
                      height: Style.space(76)
                      radius: Style.cornerRadius
                      color: Style.normalFillFor(root.foreground, root.accent)
                      border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                      border.width: 1
                      TextArea {
                        id: contenuField
                        anchors.fill: parent
                        anchors.margins: Style.space(6)
                        wrapMode: TextArea.Wrap
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        background: null
                        placeholderText: "Consigne pour le contenu…"
                      }
                    }
                  }

                  Column {
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Expression"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Rectangle {
                      width: parent.width
                      height: Style.space(76)
                      radius: Style.cornerRadius
                      color: Style.normalFillFor(root.foreground, root.accent)
                      border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                      border.width: 1
                      TextArea {
                        id: expressionField
                        anchors.fill: parent
                        anchors.margins: Style.space(6)
                        wrapMode: TextArea.Wrap
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        background: null
                        placeholderText: "Consigne pour l'expression…"
                      }
                    }
                  }
                }

                // ---- Bulletin : un tableau pour toute la classe ----
                Column {
                  id: bulletinPane
                  visible: root.appreciationMode === "bulletin"
                  width: parent.width
                  spacing: Style.spacing.md

                  readonly property real colGap: Style.space(6)
                  readonly property real refreshW: Style.space(44)
                  readonly property real avail: width - refreshW - colGap * 5
                  readonly property real nameW: avail * 0.13
                  readonly property real fieldW: avail * 0.215
                  readonly property real apprW: avail * 0.225

                  Flow {
                    width: parent.width
                    spacing: Style.spacing.huge

                    Dropdown {
                      id: bulletinMaxCharsDropdown
                      label: "Longueur max"
                      options: [
                        { value: "100", label: "100 caractères" },
                        { value: "120", label: "120 caractères" },
                        { value: "140", label: "140 caractères" },
                        { value: "160", label: "160 caractères" },
                        { value: "200", label: "200 caractères" },
                        { value: "300", label: "300 caractères" },
                        { value: "500", label: "500 caractères" },
                        { value: "800", label: "800 caractères" },
                        { value: "1000", label: "1000 caractères" }
                      ]
                      value: root.bulletinState.maxChars
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(value) { root.bulletinSetMaxChars(value) }
                    }

                    Dropdown {
                      label: "Modèle"
                      options: [{ value: "sonnet", label: "Sonnet" }, { value: "opus", label: "Opus" }]
                      value: root.bulletinState.model
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(value) { root.bulletinSetModel(value) }
                    }

                    Item {
                      width: bulletinGenerateButton.implicitWidth
                      height: bulletinMaxCharsDropdown.implicitHeight
                      Button {
                        id: bulletinGenerateButton
                        anchors.bottom: parent.bottom
                        text: root.bulletinGeneratingClass ? "Génération en cours…" : "🪄 Générer la classe"
                        bordered: true
                        enabled: !root.bulletinBusy
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.bulletinGenerateClass()
                      }
                    }

                    Item {
                      width: bulletinCopyButton.implicitWidth
                      height: bulletinMaxCharsDropdown.implicitHeight
                      Button {
                        id: bulletinCopyButton
                        anchors.bottom: parent.bottom
                        text: "📋 Copier tout"
                        bordered: true
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.bulletinCopyAll()
                      }
                    }

                    Item {
                      width: bulletinCsvButton.implicitWidth
                      height: bulletinMaxCharsDropdown.implicitHeight
                      Button {
                        id: bulletinCsvButton
                        anchors.bottom: parent.bottom
                        text: "📄 Exporter en CSV"
                        bordered: true
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.exportBulletinCsv()
                      }
                    }

                    Item {
                      width: bulletinClearButton.implicitWidth
                      height: bulletinMaxCharsDropdown.implicitHeight
                      Button {
                        id: bulletinClearButton
                        anchors.bottom: parent.bottom
                        property bool confirming: false
                        text: confirming ? "Confirmer : tout effacer ?" : "🆕 Nouvelle série"
                        bordered: true
                        enabled: !root.bulletinBusy
                        foreground: confirming ? Color.urgent : root.foreground
                        accent: root.accent
                        onClicked: {
                          if (!confirming) { confirming = true; bulletinClearConfirmTimer.restart(); return }
                          confirming = false
                          root.bulletinClearAll()
                        }
                        Timer { id: bulletinClearConfirmTimer; interval: 4000; onTriggered: bulletinClearButton.confirming = false }
                      }
                    }
                  }

                  Text {
                    visible: root.bulletinError !== ""
                    width: parent.width
                    text: root.bulletinError
                    color: Color.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }
                  Text {
                    visible: root.bulletinMessage !== ""
                    width: parent.width
                    text: root.bulletinMessage
                    color: Qt.darker(root.foreground, 1.3)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                  }

                  // header
                  Row {
                    spacing: bulletinPane.colGap
                    Text { width: bulletinPane.nameW; text: "Élève"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Text { width: bulletinPane.fieldW; text: "Travail"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Text { width: bulletinPane.fieldW; text: "Comportement"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Text { width: bulletinPane.fieldW; text: "Axe de progression"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Text { width: bulletinPane.apprW; text: "Appréciation"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                  }

                  Repeater {
                    model: root.activeClass() ? root.activeClass().students : []

                    Row {
                      id: bRow
                      required property var modelData
                      readonly property string sid: modelData.id
                      property int rev: root.bulletinRev
                      // Tallest of the four editable cells decides the row height, so no text
      // is ever cut off. Appréciation also needs room for its counter line.
      property real h0: 0
      property real h1: 0
      property real h2: 0
      readonly property real rowH: Math.max(Style.space(76), h0, h1, h2,
        apprArea.contentHeight + apprArea.topPadding + apprArea.bottomPadding + counterText.implicitHeight + Style.space(18))
                      spacing: bulletinPane.colGap

                      Text {
                        width: bulletinPane.nameW
                        height: bRow.rowH
                        verticalAlignment: Text.AlignVCenter
                        text: Store.studentLabel(bRow.modelData)
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        wrapMode: Text.WordWrap
                      }

                      Repeater {
                        model: [
                          { key: "travail", ph: "Travail…", idx: 0 },
                          { key: "comportement", ph: "Comportement…", idx: 1 },
                          { key: "axe", ph: "Axe de progression…", idx: 2 }
                        ]
                        Rectangle {
                          required property var modelData
                          width: bulletinPane.fieldW
                          height: bRow.rowH
                          radius: Style.cornerRadius
                          color: Style.normalFillFor(root.foreground, root.accent)
                          border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                          border.width: 1
                          TextArea {
                            anchors.fill: parent
                            anchors.margins: Style.space(6)
                            wrapMode: TextArea.Wrap
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.bodySmall
                            background: null
                            placeholderText: modelData.ph
                            text: { bRow.rev; return root.bulletinGet(bRow.sid, modelData.key) }
                            onTextChanged: root.bulletinSet(bRow.sid, modelData.key, text)
                            onContentHeightChanged: bRow["h" + modelData.idx] = contentHeight + topPadding + bottomPadding + Style.space(14)
                            Component.onCompleted: bRow["h" + modelData.idx] = contentHeight + topPadding + bottomPadding + Style.space(14)
                            onActiveFocusChanged: {
                              var me = bRow.sid + ":" + modelData.key
                              if (activeFocus) root.bulletinFocusOwner = me
                              else if (root.bulletinFocusOwner === me) root.bulletinFocusOwner = ""
                            }
                          }
                        }
                      }

                      Rectangle {
                        width: bulletinPane.apprW
                        height: bRow.rowH
                        radius: Style.cornerRadius
                        color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.06)
                        border.color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.35)
                        border.width: 1
                        TextArea {
                          id: apprArea
                          anchors.left: parent.left
                          anchors.right: parent.right
                          anchors.top: parent.top
                          anchors.bottom: counterText.top
                          anchors.margins: Style.space(6)
                          wrapMode: TextArea.Wrap
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          background: null
                          placeholderText: root.bulletinGeneratingClass || root.bulletinGeneratingStudentId === bRow.sid ? "…" : ""
                          text: { bRow.rev; return root.bulletinGet(bRow.sid, "text") }
                          onTextChanged: root.bulletinSet(bRow.sid, "text", text)
                          onActiveFocusChanged: {
                            var me = bRow.sid + ":text"
                            if (activeFocus) root.bulletinFocusOwner = me
                            else if (root.bulletinFocusOwner === me) root.bulletinFocusOwner = ""
                          }
                        }
                        Text {
                          id: counterText
                          anchors.right: parent.right
                          anchors.bottom: parent.bottom
                          anchors.margins: Style.space(4)
                          text: (root.bulletinRowLocked(bRow.sid) ? "🔒 " : "") + apprArea.text.length + " / " + root.bulletinState.maxChars
                          color: apprArea.text.length > parseInt(root.bulletinState.maxChars, 10) ? Color.urgent : Qt.darker(root.foreground, 1.6)
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }
                      }

                      Item {
                        width: bulletinPane.refreshW
                        height: bRow.rowH
                        Column {
                          anchors.verticalCenter: parent.verticalCenter
                          spacing: Style.space(4)
                          Button {
                            text: root.bulletinGeneratingStudentId === bRow.sid ? "…" : "↻"
                            bordered: true
                            enabled: !root.bulletinBusy
                            foreground: root.foreground
                            accent: root.accent
                            tooltipText: "Refaire l'appréciation de cet élève"
                            onClicked: root.bulletinGenerateStudent(bRow.sid)
                          }
                          Button {
                            text: "📋"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            tooltipText: "Copier cette appréciation"
                            onClicked: root.bulletinCopyStudent(bRow.sid)
                          }
                        }
                      }
                    }
                  }
                }
                Column {
                  visible: root.appreciationMode === "copies"
                  width: parent.width
                  spacing: Style.spacing.huge

                  Flow {
                    width: parent.width
                    spacing: Style.spacing.huge

                    Dropdown {
                      id: maxCharsDropdown
                      label: "Longueur max"
                      options: [
                        { value: "100", label: "100 caractères" },
                        { value: "120", label: "120 caractères" },
                        { value: "140", label: "140 caractères" },
                        { value: "160", label: "160 caractères" },
                        { value: "200", label: "200 caractères" },
                        { value: "300", label: "300 caractères" },
                        { value: "500", label: "500 caractères" },
                        { value: "800", label: "800 caractères" },
                        { value: "1000", label: "1000 caractères" }
                      ]
                      value: root.maxCharsOption
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(value) { root.maxCharsOption = value }
                    }

                    // Wrapped in an Item matching the dropdown's full height
                    // (label + gap + control) and anchored to its bottom, so
                    // this button's box lines up with the dropdown's actual
                    // trigger control rather than its label row — a bare Flow
                    // top-aligns mismatched-height children, which is what
                    // made these buttons sit visibly too high before.
                    Item {
                      width: generateButton.implicitWidth
                      height: maxCharsDropdown.implicitHeight
                      Button {
                        id: generateButton
                        anchors.bottom: parent.bottom
                        text: root.generatingAppreciation ? "Génération en cours…" : "🪄 Générer l'appréciation"
                        bordered: true
                        enabled: !root.generatingAppreciation
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.generateAppreciation()
                      }
                    }

                    Item {
                      width: newAppreciationButton.implicitWidth
                      height: maxCharsDropdown.implicitHeight
                      Button {
                        id: newAppreciationButton
                        anchors.bottom: parent.bottom
                        text: "🆕 Nouvelle appréciation"
                        bordered: true
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.resetAppreciationForm()
                      }
                    }
                  }

                  Text {
                    visible: root.appreciationError !== ""
                    width: parent.width
                    text: root.appreciationError
                    color: Color.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }

                  Column {
                    visible: root.appreciationResult !== ""
                    width: parent.width
                    spacing: Style.spacing.sm

                    Text {
                      text: "Résultat"
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                    }

                    Rectangle {
                      width: parent.width
                      height: resultText.implicitHeight + Style.space(16)
                      radius: Style.cornerRadius
                      color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.06)
                      border.color: Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.35)
                      border.width: 1

                      Text {
                        id: resultText
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: Style.space(10)
                        text: root.appreciationResult
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                      }
                    }

                    Row {
                      spacing: Style.spacing.controlGap

                      Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.appreciationResult.length + " / " + root.maxCharsOption + " caractères"
                        color: Qt.darker(root.foreground, 1.4)
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                      Button {
                        text: "📋 Copier"
                        bordered: true
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.copyAppreciation()
                      }
                      Button {
                        visible: root.appreciationMode === "copies"
                        text: "🏷 Ajouter à la planche d'étiquettes"
                        bordered: true
                        foreground: root.foreground
                        accent: root.accent
                        tooltipText: "Bientôt disponible — en attente du gabarit d'étiquettes"
                        onClicked: root.addAppreciationToLabelSheet()
                      }
                      Text {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: root.appreciationCopyFeedback !== ""
                        text: root.appreciationCopyFeedback
                        color: Qt.darker(root.foreground, 1.3)
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                      }
                    }

                    Text {
                      visible: root.labelSheetFeedback !== ""
                      width: parent.width
                      text: root.labelSheetFeedback
                      color: Qt.darker(root.foreground, 1.3)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                    }
                  }
                }
              }

              // ============================================== corrections

              Column {
                visible: root.activeFeatureTab === "corrections"
                width: parent.width
                spacing: Style.spacing.huge

                // ---- no evaluation yet for this class: creation form ----

                Column {
                  visible: !root.activeEvaluation()
                  width: parent.width
                  spacing: Style.spacing.md

                  Text {
                    text: "Nouvelle évaluation"
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                    font.bold: true
                  }

                  Column {
                    visible: root.evalTemplates.length > 0
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Charger un modèle"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Dropdown {
                      width: parent.width
                      options: [{ value: "", label: "— Choisir un modèle enregistré —" }].concat(root.evalTemplates.map(function(t) { return { value: t.id, label: t.name } }))
                      value: ""
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { if (v) root.applyEvalTemplate(v) }
                    }
                  }

                  Row {
                    width: parent.width
                    spacing: Style.spacing.controlGap
                    TextField {
                      id: evalTemplateSaveField
                      width: parent.width - Style.space(220)
                      placeholderText: "Nom du modèle à enregistrer…"
                      foreground: root.foreground
                      accent: root.accent
                      maximumLength: 160
                      text: root.evalTemplateSaveName
                      onTextChanged: root.evalTemplateSaveName = text
                    }
                    Button {
                      text: "💾 Enregistrer comme modèle"
                      bordered: true
                      enabled: root.evalTemplateSaveName.trim() !== ""
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: { root.requestSaveEvalTemplate(); evalTemplateSaveField.text = "" }
                    }
                  }

                  PanelSeparator { foreground: root.foreground; width: parent.width }

                  // Gabriel, 2026-10-11 : choisir d'abord CE QU'ON
                  // CORRIGE, parce que ça décide de la quasi-totalité du
                  // reste du formulaire. Un questionnaire n'a ni
                  // appréciation à rédiger, ni paliers, ni critères à
                  // pondérer — tous ces champs disparaissent plutôt que
                  // de rester là sans effet.
                  Column {
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Ce que l'agent doit produire"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Dropdown {
                      width: parent.width
                      options: [
                        { value: "", label: "Une appréciation rédigée (devoir rédigé)" },
                        { value: "questionnaire", label: "Une grille de questionnaire cochée (sans appréciation)" }
                      ]
                      value: root.correctionDraftPipeline
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftPipeline = v }
                    }
                    Text {
                      visible: root.correctionDraftIsQuestionnaire
                      width: parent.width
                      text: "L'agent compare chaque réponse de la copie à la réponse attendue, coche une case par item et signale les cas qu'il a dû trancher. Il ne rédige aucune appréciation et ne calcule aucune note : le total et la règle de trois sont faits par le plugin à partir des cases."
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                    }
                  }

                  Column {
                    visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Type d'exercice"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Dropdown {
                      width: parent.width
                      options: [{ value: "", label: "— Choisir un type d'exercice —" }].concat(ExerciseTypes.TYPES)
                      value: root.correctionDraftExerciseType
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftExerciseType = v; root.applyStructureDefaultsForType(v) }
                    }
                    Text {
                      visible: root.correctionDraftExerciseType !== ""
                      width: parent.width
                      text: "Aucun gabarit de consignes n'est écrit pour ce type d'exercice — les compléments ci-dessous devront porter l'intégralité des attentes (le barème a sa propre case plus bas)."
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                    }
                  }

                  Column {
                    visible: !root.correctionDraftIsQuestionnaire
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Grille de compétences (pipeline agent)"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Dropdown {
                      width: parent.width
                      // Filtered against CorrectionsStore.GRID_IDS (not just
                      // every CompetencyGrids.GRIDS entry): a grid added for
                      // Eval. Compétences only (ex. "Introduction") isn't
                      // valid here — picking it would silently fail to
                      // persist (sanitizeEvaluationParams resets gridId to
                      // "" on the next load), which is worse than just not
                      // offering it. Found by Gabriel, 2026-10-02.
                      options: [{ value: "", label: "— Aucune (ancien pipeline, une appréciation directe) —" }].concat(CompetencyGrids.GRIDS.filter(function(g) { return CorrectionsStore.GRID_IDS.indexOf(g.id) !== -1 }).map(function(g) { return { value: g.id, label: g.name } }))
                      value: root.correctionDraftGridId
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftGridId = v }
                    }
                    Text {
                      visible: root.correctionDraftGridId !== ""
                      width: parent.width
                      text: "L'agent remplira cette grille en lisant chaque copie, puis en rédigera l'appréciation — au lieu de rédiger directement une appréciation libre. Le type d'exercice, le niveau de surinterprétation et le niveau de détail ci-dessus n'ont aucun effet pour ce pipeline."
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                    }
                    Text {
                      visible: root.correctionDraftGridId === "commentaire-hybride"
                      width: parent.width
                      text: "Mode hybride : l'agent ne remplit que les critères techniques et la compréhension du texte, et relève le plan de l'élève ; la problématique, les axes, les analyses et les interprétations (👤) restent à cocher par vous. La note n'apparaît qu'une fois la grille complète, et l'appréciation se génère à la demande."
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                    }
                    Button {
                      visible: root.correctionDraftGridId !== ""
                      text: "⚖️ Répartir les points par critère"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.openDraftWeightsPopover()
                    }
                  }

                  Column {
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Titre du devoir"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    TextField {
                      id: correctionTitleField
                      width: parent.width
                      text: root.correctionDraftTitle
                      placeholderText: "ex. Contrôle chapitre 3"
                      foreground: root.foreground
                      accent: root.accent
                      maximumLength: 160
                      onTextChanged: root.correctionDraftTitle = text
                    }
                  }

                  Column {
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Dossier du devoir (contiendra les copies des élèves)"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    TextField {
                      id: correctionFolderField
                      width: parent.width
                      text: root.correctionDraftFolder
                      placeholderText: "chemin du dossier…"
                      foreground: root.foreground
                      accent: root.accent
                      maximumLength: 2000
                      onTextChanged: root.correctionDraftFolder = text
                    }
                  }

                  Row {
                    spacing: Style.spacing.controlGap

                    Button {
                      text: "✏ Manuscrit / Tapuscrit"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.openCorrectionWritingSettings()
                    }
                    Text {
                      anchors.verticalCenter: parent.verticalCenter
                      text: (root.correctionDraftWritingMode === "manuscrit" ? "Manuscrit" : "Tapuscrit")
                        + (root.correctionDraftWritingExceptions.length > 0
                          ? (" · " + root.correctionDraftWritingExceptions.length + " exception(s)")
                          : "")
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }
                  }

                  Text {
                    width: parent.width
                    text: root.correctionDraftIsQuestionnaire
                      ? "Le sujet et la grille de correction sont retrouvés automatiquement dans le dossier ci-dessus, sous les noms \"sujet.pdf\" (obligatoire) et \"grille.docx\" (obligatoire — .md ou .txt acceptés aussi). Un \"corrigé.pdf\" supplémentaire est facultatif."
                      : "Le sujet et le corrigé sont retrouvés automatiquement dans le dossier ci-dessus, sous les noms \"sujet.pdf\" (obligatoire) et \"corrigé.pdf\" (facultatif)."
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                  }

                  // ---- bloc propre au pipeline questionnaire ----
                  Column {
                    visible: root.correctionDraftIsQuestionnaire
                    width: parent.width
                    spacing: Style.spacing.sm

                    PanelSeparator { foreground: root.foreground; width: parent.width }

                    Text { text: "Grille de correction"; color: root.foreground; font.family: root.fontFamily; font.pixelSize: Style.font.body; font.bold: true }

                    Text {
                      width: parent.width
                      text: "Un tableau : première ligne = l'en-tête (la première cellule nomme la colonne des items, les suivantes sont les cases à cocher), puis un item par ligne avec la réponse attendue dans la première cellule. Les cases valent 0 à 1 réparti de gauche à droite — trois colonnes donnent 0 / 0,5 / 1."
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                    }

                    Text {
                      width: parent.width
                      text: "Mise en italique dans la grille : un passage en italique est traité comme un élément complémentaire, que l'agent ignore pour décider de la case (ex. « épithète détaché de limpidité », avec « détaché » en italique). L'italique ne compte que s'il contraste avec du texte non italique dans la même ligne — un tableau entièrement en italique est lu comme s'il ne l'était pas."
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.italic: true
                      wrapMode: Text.WordWrap
                    }

                    Row {
                      spacing: Style.spacing.controlGap
                      Button {
                        text: root.correctionDraftQuestionnaireReading ? "Lecture…" : "🔍 Vérifier la grille"
                        bordered: true
                        enabled: !root.correctionDraftQuestionnaireReading && root.correctionDraftFolder.trim() !== ""
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.startQuestionnaireGridRead(root.correctionDraftFolder, false)
                      }
                      Text {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: root.correctionDraftQuestionnaireGrid !== null
                        text: root.correctionDraftQuestionnaireGrid
                          ? ("✔ " + root.correctionDraftQuestionnaireGrid.rows.length + " items  ·  cases : " + root.correctionDraftQuestionnaireGrid.columns.join(" / "))
                          : ""
                        color: root.gradeValidatedColor
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        textFormat: Text.PlainText
                      }
                    }

                    Text {
                      visible: root.correctionDraftQuestionnaireError !== ""
                      width: parent.width
                      text: root.correctionDraftQuestionnaireError
                      color: Color.urgent
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                      textFormat: Text.PlainText
                    }

                    Column {
                      visible: root.correctionDraftQuestionnaireGrid !== null
                      width: parent.width
                      spacing: Style.spacing.xxs
                      Repeater {
                        model: root.correctionDraftQuestionnaireGrid
                          ? root.correctionDraftQuestionnaireGrid.rows.slice(0, 5)
                          : []
                        delegate: Text {
                          required property var modelData
                          required property int index
                          width: parent.width
                          text: (index + 1) + ".  " + modelData.text
                          color: Qt.darker(root.foreground, 1.5)
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                          textFormat: Text.PlainText
                        }
                      }
                      Text {
                        visible: !!(root.correctionDraftQuestionnaireGrid && root.correctionDraftQuestionnaireGrid.rows.length > 5)
                        text: root.correctionDraftQuestionnaireGrid
                          ? ("… et " + (root.correctionDraftQuestionnaireGrid.rows.length - 5) + " autres")
                          : ""
                        color: Qt.darker(root.foreground, 1.5)
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }

                    Dropdown {
                      width: Style.space(200)
                      label: "Note finale sur"
                      options: [
                        { value: "20", label: "/ 20" },
                        { value: "15", label: "/ 15" },
                        { value: "10", label: "/ 10" },
                        { value: "5", label: "/ 5" }
                      ]
                      value: String(root.correctionDraftQuestionnaireBareme)
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftQuestionnaireBareme = Number(v) }
                    }

                    Text { text: "Consignes pour l'agent"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Text {
                      width: parent.width
                      text: "Dites ici dans quel cas cocher quelle case, et surtout jusqu'où être sévère sur une réponse juste mais incomplète : c'est le seul vrai réglage de ce pipeline, l'agent n'a aucun seuil par défaut."
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                    }
                    Rectangle {
                      width: parent.width
                      height: Style.space(150)
                      radius: Style.cornerRadius
                      color: Style.normalFillFor(root.foreground, root.accent)
                      border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                      border.width: 1
                      ScrollView {
                        anchors.fill: parent
                        anchors.margins: Style.space(6)
                        clip: true
                        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                        TextArea {
                          id: questionnaireConsignesField
                          wrapMode: TextArea.Wrap
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.body
                          background: null
                          text: root.correctionDraftQuestionnaireConsignes
                          placeholderText: "Ex. Non = ni la nature ni la fonction n'est juste. Partiel = l'une des deux seulement. Oui = les deux. Pour un mot sans fonction, la seule nature juste suffit pour Oui."
                          onTextChanged: root.correctionDraftQuestionnaireConsignes = text
                        }
                      }
                    }
                  }

                  PanelSeparator { foreground: root.foreground; width: parent.width }

                  Column {
                    width: parent.width
                    spacing: Style.spacing.md
                    Text { text: "Paramètres de cette évaluation"; color: root.foreground; font.family: root.fontFamily; font.pixelSize: Style.font.body; font.bold: true }

                    // Only feeds consigne.md (ConsignesBuilder), never
                    // generated at all once a grille is selected — see
                    // requestCreateEvaluation()/finalizeCorrectionCreation().
                    // Gabriel, 2026-10-02: hidden in grid mode, same
                    // convention as "Type d'exercice"/"Niveau de
                    // surinterprétation"/"Niveau de détail" above.
                    Dropdown {
                      visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                      width: parent.width
                      label: "Nature de l'évaluation"
                      options: ConsignesBuilder.NATURE_OPTIONS
                      value: root.correctionDraftNature
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftNature = v }
                    }

                    Dropdown {
                      visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                      width: parent.width
                      label: "Type d'évaluation"
                      options: ConsignesBuilder.TYPE_OPTIONS
                      value: root.correctionDraftType
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftType = v }
                    }

                    NumberField {
                      visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                      label: "Durée de l'épreuve (minutes)"
                      value: root.correctionDraftDuree
                      from: 5
                      to: 600
                      stepSize: 5
                      foreground: root.foreground
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onModified: function(v) { root.correctionDraftDuree = v }
                    }

                    Dropdown {
                      width: parent.width
                      label: "Niveau de classe"
                      options: ConsignesBuilder.NIVEAU_CLASSE_OPTIONS
                      value: root.correctionDraftNiveauClasse
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftNiveauClasse = v }
                    }

                    Dropdown {
                      visible: root.correctionDraftGridId === "commentaire-guide"
                      width: parent.width
                      label: "Ce que le sujet donne à l'élève"
                      options: [
                        { value: "tout", label: "Problématique, axes et sous-parties" },
                        { value: "axes-sous-parties", label: "Axes et sous-parties" },
                        { value: "axes", label: "Axes seulement" }
                      ]
                      value: root.correctionDraftGuideMode
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftGuideMode = v }
                    }

                    Column {
                      visible: !root.correctionDraftIsQuestionnaire
                      width: parent.width
                      spacing: Style.spacing.xxs
                      Text { text: "Niveau de bienveillance : " + root.correctionDraftBienveillance + "/10"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                      PanelSlider {
                        width: parent.width
                        bar: null
                        minimum: 0
                        maximum: 10
                        integer: true
                        value: root.correctionDraftBienveillance
                        onMoved: function(v) { root.correctionDraftBienveillance = v }
                      }
                    }

                    Toggle {
                      visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                      width: parent.width
                      label: "Prise de notes acceptée"
                      description: "Sinon, une rédaction complète est exigée."
                      checked: root.correctionDraftPriseDeNotes
                      foreground: root.foreground
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onClicked: root.correctionDraftPriseDeNotes = !root.correctionDraftPriseDeNotes
                    }

                    Toggle {
                      visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                      width: parent.width
                      label: "Sujet à traiter intégralement"
                      description: "Coché = une copie incomplète doit être signalée comme telle."
                      checked: root.correctionDraftCompletudeExigee
                      foreground: root.foreground
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onClicked: root.correctionDraftCompletudeExigee = !root.correctionDraftCompletudeExigee
                    }


                    Dropdown {
                      visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                      width: parent.width
                      label: "Niveau de surinterprétation"
                      options: ConsignesBuilder.SURINTERPRETATION_OPTIONS
                      value: root.correctionDraftSurinterpretation
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftSurinterpretation = v }
                    }

                    Dropdown {
                      visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                      width: parent.width
                      label: "Niveau de détail de l'appréciation"
                      options: ConsignesBuilder.DETAIL_OPTIONS
                      value: root.correctionDraftNiveauDetail
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.correctionDraftNiveauDetail = v }
                    }
                  }

                  // ---- structure de l'appréciation (pipeline sans grille) ----
                  // Gabriel, 2026-10-03: chaque partie est désormais optionnelle
                  // plutôt qu'imposée — voir CorrectionPromptBuilder.build() et
                  // applyStructureDefaultsForType() pour la précoche par type.

                  Column {
                    visible: root.correctionDraftGridId === "" && !root.correctionDraftIsQuestionnaire
                    width: parent.width
                    spacing: Style.spacing.md
                    Text { text: "Structure de l'appréciation"; color: root.foreground; font.family: root.fontFamily; font.pixelSize: Style.font.body; font.bold: true }

                    Toggle {
                      width: parent.width
                      label: "Partie \"Méthode\""
                      description: "Organisation, démarche, structure du devoir — pertinent pour un exercice en rédaction continue (commentaire, dissertation, essai...), pas pour un questionnaire."
                      checked: root.correctionDraftStructMethode
                      foreground: root.foreground
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onClicked: root.correctionDraftStructMethode = !root.correctionDraftStructMethode
                    }
                    Column {
                      visible: root.correctionDraftStructMethode
                      width: parent.width
                      spacing: Style.spacing.xxs
                      Repeater {
                        width: parent.width
                        model: root.correctionDraftMethodeCriteres
                        Row {
                          width: parent.width
                          spacing: Style.spacing.controlGap
                          Text {
                            width: parent.width - (root.correctionDraftNotee ? Style.space(170) : Style.space(40))
                            anchors.verticalCenter: parent.verticalCenter
                            text: "• " + modelData.text
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.bodySmall
                            wrapMode: Text.WordWrap
                          }
                          NumberField {
                            visible: root.correctionDraftNotee
                            width: Style.space(110)
                            value: root.correctionDraftCriteriaPoints[modelData.id] || 0
                            from: 0
                            to: 20
                            stepSize: 1
                            foreground: root.foreground
                            accent: root.accent
                            fontFamily: root.fontFamily
                            onModified: function(v) { root.setCriterionPoints(modelData.id, v) }
                          }
                          Button {
                            text: "✕"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.removeCritere("methode", modelData.id)
                          }
                        }
                      }
                      Row {
                        width: parent.width
                        spacing: Style.spacing.controlGap
                        TextField {
                          id: methodeCritereField
                          width: parent.width - Style.space(140)
                          placeholderText: "Ajouter un critère précis…"
                          foreground: root.foreground
                          accent: root.accent
                          maximumLength: 500
                          Keys.onReturnPressed: { root.addCritere("methode", text); text = "" }
                        }
                        Button {
                          text: "Ajouter le critère"
                          bordered: true
                          foreground: root.foreground
                          accent: root.accent
                          onClicked: { root.addCritere("methode", methodeCritereField.text); methodeCritereField.text = "" }
                        }
                      }
                    }

                    Toggle {
                      width: parent.width
                      label: "Partie \"Contenu\""
                      description: "Compréhension, analyse, interprétation du texte."
                      checked: root.correctionDraftStructContenu
                      foreground: root.foreground
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onClicked: root.correctionDraftStructContenu = !root.correctionDraftStructContenu
                    }
                    Column {
                      visible: root.correctionDraftStructContenu
                      width: parent.width
                      spacing: Style.spacing.xxs
                      Repeater {
                        width: parent.width
                        model: root.correctionDraftContenuCriteres
                        Row {
                          width: parent.width
                          spacing: Style.spacing.controlGap
                          Text {
                            width: parent.width - (root.correctionDraftNotee ? Style.space(170) : Style.space(40))
                            anchors.verticalCenter: parent.verticalCenter
                            text: "• " + modelData.text
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.bodySmall
                            wrapMode: Text.WordWrap
                          }
                          NumberField {
                            visible: root.correctionDraftNotee
                            width: Style.space(110)
                            value: root.correctionDraftCriteriaPoints[modelData.id] || 0
                            from: 0
                            to: 20
                            stepSize: 1
                            foreground: root.foreground
                            accent: root.accent
                            fontFamily: root.fontFamily
                            onModified: function(v) { root.setCriterionPoints(modelData.id, v) }
                          }
                          Button {
                            text: "✕"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.removeCritere("contenu", modelData.id)
                          }
                        }
                      }
                      Row {
                        width: parent.width
                        spacing: Style.spacing.controlGap
                        TextField {
                          id: contenuCritereField
                          width: parent.width - Style.space(140)
                          placeholderText: "Ajouter un critère précis…"
                          foreground: root.foreground
                          accent: root.accent
                          maximumLength: 500
                          Keys.onReturnPressed: { root.addCritere("contenu", text); text = "" }
                        }
                        Button {
                          text: "Ajouter le critère"
                          bordered: true
                          foreground: root.foreground
                          accent: root.accent
                          onClicked: { root.addCritere("contenu", contenuCritereField.text); contenuCritereField.text = "" }
                        }
                      }
                    }

                    Toggle {
                      width: parent.width
                      label: "Partie \"Expression écrite\""
                      description: "Langue, orthographe, style, niveau de langue."
                      checked: root.correctionDraftStructLangue
                      foreground: root.foreground
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onClicked: root.correctionDraftStructLangue = !root.correctionDraftStructLangue
                    }
                    Column {
                      visible: root.correctionDraftStructLangue
                      width: parent.width
                      spacing: Style.spacing.xxs
                      Repeater {
                        width: parent.width
                        model: root.correctionDraftLangueCriteres
                        Row {
                          width: parent.width
                          spacing: Style.spacing.controlGap
                          Text {
                            width: parent.width - (root.correctionDraftNotee ? Style.space(170) : Style.space(40))
                            anchors.verticalCenter: parent.verticalCenter
                            text: "• " + modelData.text
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.bodySmall
                            wrapMode: Text.WordWrap
                          }
                          NumberField {
                            visible: root.correctionDraftNotee
                            width: Style.space(110)
                            value: root.correctionDraftCriteriaPoints[modelData.id] || 0
                            from: 0
                            to: 20
                            stepSize: 1
                            foreground: root.foreground
                            accent: root.accent
                            fontFamily: root.fontFamily
                            onModified: function(v) { root.setCriterionPoints(modelData.id, v) }
                          }
                          Button {
                            text: "✕"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.removeCritere("langue", modelData.id)
                          }
                        }
                      }
                      Row {
                        width: parent.width
                        spacing: Style.spacing.controlGap
                        TextField {
                          id: langueCritereField
                          width: parent.width - Style.space(140)
                          placeholderText: "Ajouter un critère précis…"
                          foreground: root.foreground
                          accent: root.accent
                          maximumLength: 500
                          Keys.onReturnPressed: { root.addCritere("langue", text); text = "" }
                        }
                        Button {
                          text: "Ajouter le critère"
                          bordered: true
                          foreground: root.foreground
                          accent: root.accent
                          onClicked: { root.addCritere("langue", langueCritereField.text); langueCritereField.text = "" }
                        }
                      }
                    }

                    Toggle {
                      width: parent.width
                      label: "Évaluation notée ?"
                      description: "Décoché, l'agent ne propose aucune note (N/A) pour ces copies."
                      checked: root.correctionDraftNotee
                      foreground: root.foreground
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onClicked: root.correctionDraftNotee = !root.correctionDraftNotee
                    }
                    Text {
                      visible: root.correctionDraftNotee
                      width: parent.width
                      text: "Un critère sans points n'est pas noté (juste un point à vérifier dans la prose). Pour un critère pondéré : Palier 1 = 0 pt, Palier 2 = 1/3 des points, Palier 3 = 2/3, Palier 4 = la totalité — la note finale est la somme sur /20. Sans aucun critère pondéré, l'agent revient à proposer librement trois notes (sévère/neutre/bienveillante), calibrées par le barème ci-dessous."
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.italic: true
                      wrapMode: Text.WordWrap
                    }
                    Column {
                      visible: root.correctionDraftNotee
                      width: parent.width
                      spacing: Style.spacing.xxs
                      Text { text: "Barème"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                      Rectangle {
                        width: parent.width
                        height: Style.space(88)
                        radius: Style.cornerRadius
                        color: Style.normalFillFor(root.foreground, root.accent)
                        border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                        border.width: 1
                        ScrollView {
                          anchors.fill: parent
                          anchors.margins: Style.space(6)
                          clip: true
                          ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                          TextArea {
                            id: correctionBaremeField
                            wrapMode: TextArea.Wrap
                            color: root.foreground
                            font.family: root.fontFamily
                            font.pixelSize: Style.font.body
                            background: null
                            text: root.correctionDraftBareme
                            placeholderText: "Paliers ou barème indicatif, pour calibrer les notes proposées…"
                            onTextChanged: root.correctionDraftBareme = text
                          }
                        }
                      }
                    }
                  }

                  Column {
                    visible: !root.correctionDraftIsQuestionnaire
                    width: parent.width
                    spacing: Style.spacing.xxs
                    Text { text: "Compléments propres à cette évaluation"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                    Rectangle {
                      width: parent.width
                      height: Style.space(88)
                      radius: Style.cornerRadius
                      color: Style.normalFillFor(root.foreground, root.accent)
                      border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                      border.width: 1
                      ScrollView {
                        anchors.fill: parent
                        anchors.margins: Style.space(6)
                        clip: true
                        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                        TextArea {
                          id: correctionComplementsField
                          wrapMode: TextArea.Wrap
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.body
                          background: null
                          text: root.correctionDraftComplements
                          placeholderText: "Contexte, niveau, attentes propres à cette évaluation…"
                          onTextChanged: root.correctionDraftComplements = text
                        }
                      }
                    }
                  }

                  PanelSeparator { foreground: root.foreground; width: parent.width }

                  Text {
                    // Le pipeline questionnaire ne lit ni agent.md ni
                    // consigne.md : tout ce qu'il sait de la correction
                    // tient dans la grille et dans la case "Consignes
                    // pour l'agent" ci-dessus.
                    visible: !root.correctionDraftIsQuestionnaire
                    width: parent.width
                    text: "Agent (markdown) : " + (root.agentPath || "non configuré") + " — réglage global, voir le bouton \"🔄 Synchro\" en haut."
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WrapAnywhere
                  }

                  Text {
                    visible: root.correctionCreateError !== ""
                    width: parent.width
                    text: root.correctionCreateError
                    color: Color.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }

                  Row {
                    spacing: Style.spacing.controlGap

                    Button {
                      text: root.correctionCreating ? "Vérification…" : "✅ Créer l'évaluation"
                      bordered: true
                      enabled: !root.correctionCreating
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.requestCreateEvaluation()
                    }
                  }
                }

                // ---- evaluation exists: results table ----

                Column {
                  visible: !!root.activeEvaluation()
                  width: parent.width
                  spacing: Style.spacing.huge

                  Item {
                    width: parent.width
                    height: Math.max(correctionEvalTitle.implicitHeight, correctionHeaderButtons.implicitHeight)

                    Column {
                      id: correctionEvalTitle
                      anchors.left: parent.left
                      anchors.right: correctionHeaderButtons.left
                      anchors.rightMargin: Style.spacing.controlGap
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.spacing.xxs

                      Text {
                        text: "📝 " + (root.activeEvaluation() ? root.activeEvaluation().title : "")
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.title
                        font.bold: true
                        wrapMode: Text.WordWrap
                        width: parent.width
                        textFormat: Text.PlainText
                      }
                      Text {
                        text: root.activeEvaluation() ? root.activeEvaluation().folderPath : ""
                        color: Qt.darker(root.foreground, 1.5)
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WrapAnywhere
                        width: parent.width
                        textFormat: Text.PlainText
                      }
                      Text {
                        visible: !!root.activeEvaluation()
                        text: root.activeEvaluation()
                          ? ((root.activeEvaluation().writingMode === "manuscrit" ? "Manuscrit" : "Tapuscrit")
                            + (root.activeEvaluation().writingExceptions.length > 0
                              ? (" · " + root.activeEvaluation().writingExceptions.length + " exception(s)")
                              : ""))
                          : ""
                        color: Qt.darker(root.foreground, 1.4)
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        textFormat: Text.PlainText
                      }
                    }

                    Row {
                      id: correctionHeaderButtons
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.spacing.controlGap

                      Button {
                        text: "✏ Manuscrit / Tapuscrit"
                        bordered: true
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.openCorrectionWritingSettings()
                      }
                      Button {
                        text: root.correctionMatching ? "Recherche…" : "🔄 Rattacher les copies"
                        bordered: true
                        enabled: !root.correctionMatching
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.refreshCorrectionCopies()
                      }
                      Button {
                        visible: !!(root.activeEvaluation() && root.activeEvaluation().gridId)
                        text: "⚖️ Répartir les points"
                        bordered: true
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.openWeightsPopover()
                      }
                      Dropdown {
                        visible: !!(root.activeEvaluation() && !root.activeEvaluation().gridId && root.activeEvaluation().pipeline !== "questionnaire")
                        width: Style.space(160)
                        options: ConsignesBuilder.DETAIL_OPTIONS
                        value: root.activeEvaluation() ? root.activeEvaluation().niveauDetail : "moyen"
                        foreground: root.foreground
                        background: root.background
                        accent: root.accent
                        fontFamily: root.fontFamily
                        onChanged: function(v) { root.setEvaluationNiveauDetail(v) }
                      }
                      Button {
                        text: "🆕 Nouvelle évaluation"
                        bordered: true
                        foreground: root.foreground
                        accent: Color.urgent
                        onClicked: root.requestNewEvaluation()
                      }
                    }
                  }

                  // Modèle et effort de l'agent (Gabriel, 2026-10-15) — hors du
                  // wizard de création : modifiables à tout moment, par
                  // évaluation, et pris en compte à la prochaine correction.
                  Row {
                    visible: !!root.activeEvaluation()
                    spacing: Style.spacing.controlGap

                    Text {
                      anchors.verticalCenter: parent.verticalCenter
                      text: "Modèle"
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                    Dropdown {
                      width: Style.space(200)
                      options: [
                        { value: "", label: "Par défaut (config. Claude)" },
                        { value: "sonnet", label: "Sonnet" },
                        { value: "opus", label: "Opus" }
                      ]
                      value: root.activeEvaluation() ? (root.activeEvaluation().agentModel || "") : ""
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.setEvaluationAgentOptions(v, root.activeEvaluation() ? root.activeEvaluation().agentEffort : "") }
                    }
                    Text {
                      anchors.verticalCenter: parent.verticalCenter
                      text: "Effort"
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                    Dropdown {
                      width: Style.space(200)
                      options: [
                        { value: "", label: "Par défaut" },
                        { value: "low", label: "Faible" },
                        { value: "medium", label: "Moyen" },
                        { value: "high", label: "Élevé" },
                        { value: "xhigh", label: "Très élevé" },
                        { value: "max", label: "Maximum" }
                      ]
                      value: root.activeEvaluation() ? (root.activeEvaluation().agentEffort || "") : ""
                      foreground: root.foreground
                      background: root.background
                      accent: root.accent
                      fontFamily: root.fontFamily
                      onChanged: function(v) { root.setEvaluationAgentOptions(root.activeEvaluation() ? root.activeEvaluation().agentModel : "", v) }
                    }
                  }

                  // Archives (Gabriel, 2026-10-15) : garder un paquet avant de
                  // le remplacer — voir lib/ArchiveStore.js.
                  Row {
                    visible: !!root.activeEvaluation()
                    spacing: Style.spacing.controlGap

                    Button {
                      text: "📦 Archiver l'évaluation"
                      bordered: true
                      enabled: !root._archiveInFlight
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.startArchive("manual")
                    }
                    Button {
                      text: "🗂 Archives"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.openArchivesPopover()
                    }
                  }
                  Text {
                    visible: root.archiveFeedback !== "" && !root.archivesPopoverOpen
                    width: parent.width
                    text: root.archiveFeedback
                    color: Qt.darker(root.foreground, 1.3)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }

                  // Lot en pause : quota épuisé ou surcharge durable.
                  Column {
                    visible: root.correctionPaused
                    width: parent.width
                    spacing: Style.spacing.xs

                    Text {
                      width: parent.width
                      text: "⏸ Lot en pause — " + root.correctionPauseReason
                      color: Color.urgent
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.bold: true
                      wrapMode: Text.WordWrap
                      textFormat: Text.PlainText
                    }
                    Row {
                      spacing: Style.spacing.controlGap
                      Button {
                        text: "▶ Reprendre (" + root.correctionQueue.length + " restante" + (root.correctionQueue.length > 1 ? "s" : "") + ")"
                        bordered: true
                        foreground: root.foreground
                        accent: root.accent
                        onClicked: root.resumeCorrectionQueue()
                      }
                      Button {
                        text: "Abandonner le lot"
                        bordered: true
                        foreground: root.foreground
                        accent: Color.urgent
                        onClicked: root.abandonPausedCorrectionBatch()
                      }
                    }
                  }

                  // Exports de classe du pipeline questionnaire (Gabriel,
                  // 2026-10-13). Ligne à part plutôt que dans l'en-tête
                  // ci-dessus : cette Row est ancrée à droite et ne se
                  // replie pas si la fenêtre est étroite.
                  Row {
                    visible: !!(root.activeEvaluation() && root.activeEvaluation().pipeline === "questionnaire")
                    spacing: Style.spacing.controlGap

                    Button {
                      text: "📊 Exporter les notes (.csv)"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.exportQuestionnaireCsv()
                    }
                    Button {
                      text: "📑 Exporter toutes les grilles corrigées (.pdf)"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.exportQuestionnaireClassPdf()
                    }
                  }

                  // Exports de classe, évaluations par grille de compétences
                  // (Gabriel, 2026-10-21).
                  Row {
                    visible: root.evaluationIsCompetency()
                    spacing: Style.spacing.controlGap

                    Button {
                      text: "📊 Exporter les notes (.csv)"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.exportCompetencyCsv()
                    }
                    Button {
                      text: "📑 Exporter toutes les grilles corrigées (.pdf)"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.exportCompetencyClassPdf()
                    }
                    Button {
                      text: (root.reportRunning && root._reportMode === "full") ? "⏹ Annuler le rapport" : "📈 Rapport de correction (.pdf)"
                      bordered: true
                      enabled: !root.reportRunning || root._reportMode === "full"
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Statistiques par critère et synthèse des fautes récurrentes de la classe, à partir des commentaires par critère (un court appel agent par critère, sans noms d'élèves)"
                      onClicked: root.reportRunning ? root.cancelCompetencyReport() : root.startCompetencyReport("full")
                    }
                    Button {
                      text: (root.reportRunning && root._reportMode === "student") ? "⏹ Annuler le bilan" : "📄 Bilan élèves / familles (.pdf)"
                      bordered: true
                      enabled: !root.reportRunning || root._reportMode === "student"
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Une page : moyenne et, pour chaque critère dans l'ordre de la fiche, un schéma coloré et une phrase (anonyme, avec quelques citations pour la compréhension et la langue)"
                      onClicked: root.reportRunning ? root.cancelCompetencyReport() : root.startCompetencyReport("student")
                    }
                  }

                  PanelSeparator { foreground: root.foreground; width: parent.width }

                  Column {
                    width: parent.width
                    spacing: Style.spacing.lg

                    Repeater {
                      model: root.activeClass() ? root.activeClass().students : []
                      delegate: Column {
                        id: correctionRow
                        required property var modelData
                        width: parent.width
                        spacing: Style.spacing.xs

                        readonly property var entry: root.activeEvaluation() ? CorrectionsStore.studentEntry(root.activeEvaluation(), modelData.id) : CorrectionsStore.emptyStudentEntry()
                        readonly property bool queued: root.isCorrectionQueued(modelData.id)
                        readonly property bool isWritingException: root.activeEvaluation() ? root.activeEvaluation().writingExceptions.indexOf(modelData.id) !== -1 : false
                        readonly property color statusColor: entry.status === "error" ? Color.urgent
                          : (entry.status === "done" && entry.needsReview && !entry.reviewed) ? "#c98a3a"
                          : root.accent

                        // Readability dot next to "Copier le code" — the agent's own
                        // self-reported reading-difficulty level for this copy (see
                        // CorrectionPromptBuilder's LISIBILITE step and Gabriel, 2026-09-18).
                        // "" (no signal, ex. a pre-existing correction) shows no dot at all.
                        readonly property color lisibiliteColor: entry.lisibilite === "illisible" ? Color.urgent
                          : entry.lisibilite === "difficile" ? "#c98a3a"
                          : root.gradeValidatedColor
                        readonly property string lisibiliteLabel: entry.lisibilite === "illisible"
                          ? "Copie jugée illisible par l'agent : il a renoncé à surinterpréter, appréciation et notes non fiables — à relire vous-même."
                          : entry.lisibilite === "difficile"
                          ? "Quelques passages ont gêné la lecture de l'agent (graphie ou organisation) — voir le log pour le détail."
                          : "Copie bien lisible pour l'agent, aucun souci de compréhension."

                        Text {
                          text: Store.studentLabel(correctionRow.modelData)
                            + (correctionRow.isWritingException
                              ? ("  ·  " + (root.activeEvaluation().writingMode === "manuscrit" ? "tapuscrit" : "manuscrit") + " (exception)")
                              : "")
                            + (correctionRow.entry.excluded ? "  ·  retiré(e)" : "")
                          color: correctionRow.entry.excluded ? Qt.darker(root.foreground, 1.4)
                            : (correctionRow.entry.copyPath === "" ? Color.urgent : root.foreground)
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.body
                          font.bold: true
                          textFormat: Text.PlainText
                        }

                        // Un questionnaire ne produit aucune appréciation :
                        // sans cette branche, une copie corrigée resterait
                        // affichée "pas encore corrigée". Ce qui en tient
                        // lieu, c'est le décompte par case.
                        readonly property bool usesQuestionnaire: !!(root.activeEvaluation() && root.activeEvaluation().pipeline === "questionnaire")

                        Text {
                          width: parent.width
                          text: correctionRow.entry.excluded ? "Retiré(e) de la correction."
                            : correctionRow.entry.status === "running" ? "Correction en cours…"
                            : correctionRow.entry.status === "error" ? ("Échec : " + correctionRow.entry.error)
                            : (correctionRow.usesQuestionnaire && correctionRow.entry.status === "done") ? root.questionnaireTallyLabel(correctionRow.modelData.id)
                            : (correctionRow.usesBullets && correctionRow.entry.status === "done") ? (correctionRow.entry.commentBullets.length + " commentaire(s) — voir « Compétences ».")
                            : correctionRow.entry.appreciation !== "" ? correctionRow.entry.appreciation
                            : correctionRow.entry.copyPath !== "" ? "Copie rattachée, pas encore corrigée."
                            : "Copie non rattachée."
                          color: correctionRow.entry.excluded ? Qt.darker(root.foreground, 1.4) : correctionRow.statusColor
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          wrapMode: Text.WordWrap
                          textFormat: Text.PlainText
                        }

                        // Criteria where the agent said it hesitated between two
                        // paliers (Gabriel, 2026-10-15) — a warning to look at
                        // them first; cleared per criterion once he picks a cell.
                        readonly property int doubtCount: Object.keys(entry.competencyDoubts || {}).length
                        Text {
                          visible: !correctionRow.entry.excluded && correctionRow.entry.status === "done" && correctionRow.doubtCount > 0
                          width: parent.width
                          text: "⚠ " + correctionRow.doubtCount + (correctionRow.doubtCount > 1 ? " critères où l'agent a hésité" : " critère où l'agent a hésité") + " — à trancher dans « Compétences »."
                          color: "#c98a3a"
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          font.bold: true
                          wrapMode: Text.WordWrap
                        }

                        readonly property bool usesGrid: !!(root.activeEvaluation() && root.activeEvaluation().gridId)
                        readonly property bool usesBullets: root.evaluationUsesBullets(root.activeEvaluation())

                        // "Commentaire guidé": 1/3-temps aménagement, ticked
                        // BEFORE launching the correction (Gabriel,
                        // 2026-10-15) — sous-partie II-b not required.
                        // Unrelated to the questionnaire's margin
                        // compensation button further down.
                        Toggle {
                          visible: correctionRow.usesBullets && !correctionRow.entry.excluded
                          width: parent.width
                          label: "1/3 temps"
                          description: "Sous-partie II-b non exigée pour cet élève."
                          checked: correctionRow.entry.tiersTempsAmenage
                          foreground: root.foreground
                          accent: root.accent
                          fontFamily: root.fontFamily
                          onClicked: root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), correctionRow.modelData.id, { tiersTempsAmenage: !correctionRow.entry.tiersTempsAmenage })
                        }

                        ButtonGroup {
                          visible: !correctionRow.entry.excluded && correctionRow.entry.status === "done" && !correctionRow.usesGrid && !correctionRow.usesQuestionnaire
                          width: parent.width
                          options: [
                            { value: "severe", label: "Sévère : " + (correctionRow.entry.grades.severe || "—") },
                            { value: "neutre", label: "Neutre : " + (correctionRow.entry.grades.neutre || "—") },
                            { value: "bienveillante", label: "Bienveillante : " + (correctionRow.entry.grades.bienveillante || "—") }
                          ]
                          value: correctionRow.entry.selectedGrade
                          foreground: root.foreground
                          background: root.background
                          accent: root.gradeValidatedColor
                          fontFamily: root.fontFamily
                          onChanged: function(value) { root.selectCorrectionGrade(correctionRow.modelData.id, value) }
                        }

                        // Grid-first pipeline's own grade: one exact number
                        // now (Gabriel, 2026-09-27), summed from points ×
                        // palier per critère — no click-to-validate here, he
                        // writes the definitive grade by hand on the copy
                        // itself. Always the EFFECTIVE note (his override if
                        // he's saved one, otherwise the live automatic
                        // calculation) — never a cached value, see
                        // competencyEffectiveNote().
                        readonly property var effectiveNote: root.competencyEffectiveNote(correctionRow.modelData.id)
                        Text {
                          visible: !correctionRow.entry.excluded && correctionRow.entry.status === "done" && correctionRow.usesGrid
                          text: correctionRow.effectiveNote.severe ? ("Note : " + correctionRow.effectiveNote.severe + " / 20") : (root.competencyIsHybrid() ? "À compléter (critères enseignant)" : "Note : — / 20")
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                        }

                        Text {
                          visible: !correctionRow.entry.excluded && correctionRow.entry.status === "done" && correctionRow.usesQuestionnaire
                          text: "Note : " + (root.questionnaireEffectiveNoteLabel(correctionRow.modelData.id) || "—")
                            + (correctionRow.entry.noteSevere !== "" ? "  (corrigée à la main)" : "")
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          textFormat: Text.PlainText
                        }

                        Flow {
                          width: parent.width
                          spacing: Style.spacing.controlGap

                          Button {
                            visible: !correctionRow.entry.excluded
                            text: correctionRow.queued ? "⏳ En file d'attente"
                              : correctionRow.entry.status === "running" ? "⏳ En cours…"
                              : (correctionRow.entry.appreciation !== "" || (correctionRow.usesBullets && correctionRow.entry.status === "done")) ? "🔁 Recorriger"
                              : "🚀 Corriger"
                            bordered: true
                            enabled: correctionRow.entry.copyPath !== "" && correctionRow.entry.status !== "running" && !correctionRow.queued
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.requestCorrectStudent(correctionRow.modelData.id)
                          }
                          Button {
                            visible: !correctionRow.entry.excluded && correctionRow.entry.status === "running"
                            text: "⏹ Stopper"
                            bordered: true
                            foreground: root.foreground
                            accent: Color.urgent
                            // Stops the run in progress AND drops everything
                            // still queued behind it — see cancelCorrectionRun()
                            // and Gabriel, 2026-09-27 (a batch launched by
                            // mistake had no way to be stopped short of
                            // killing the underlying process by hand).
                            onClicked: root.cancelCorrectionRun()
                          }
                          Button {
                            visible: !correctionRow.entry.excluded
                            text: "👁 Voir la copie"
                            bordered: true
                            enabled: correctionRow.entry.copyPath !== ""
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.openCorrectionCopy(correctionRow.entry.copyPath)
                          }
                          Row {
                            visible: !correctionRow.entry.excluded
                            spacing: Style.spacing.xs

                            Button {
                              visible: !correctionRow.usesQuestionnaire
                              text: "📋 Copier le code"
                              bordered: true
                              enabled: correctionRow.entry.appreciation !== "" || correctionRow.entry.commentBullets.length > 0
                              foreground: root.foreground
                              accent: root.accent
                              onClicked: root.copyCorrectionAppreciation(correctionRow.usesBullets ? root.commentBulletsCopyText(correctionRow.entry) : correctionRow.entry.appreciation)
                            }

                            Rectangle {
                              visible: correctionRow.entry.lisibilite !== ""
                              anchors.verticalCenter: parent.verticalCenter
                              width: 10
                              height: 10
                              radius: 5
                              color: correctionRow.lisibiliteColor

                              MouseArea {
                                id: lisibiliteDotArea
                                anchors.fill: parent
                                anchors.margins: -4
                                hoverEnabled: true
                              }
                              ToolTip {
                                visible: lisibiliteDotArea.containsMouse
                                text: correctionRow.lisibiliteLabel
                                delay: 300
                              }
                            }
                          }
                          Button {
                            visible: !correctionRow.entry.excluded
                            text: "📄 Log"
                            bordered: true
                            foreground: root.foreground
                            accent: correctionRow.statusColor
                            onClicked: root.openCorrectionLog(correctionRow.modelData.id)
                          }
                          Button {
                            visible: !correctionRow.entry.excluded && correctionRow.usesGrid
                            text: "🧩 Compétences"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.openCompetencyGridPopover(correctionRow.modelData.id)
                          }
                          Button {
                            visible: !correctionRow.entry.excluded && correctionRow.usesQuestionnaire
                            text: "🧾 Grille"
                            bordered: true
                            enabled: correctionRow.entry.status === "done"
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.openQuestionnairePopover(correctionRow.modelData.id)
                          }
                          Button {
                            visible: !correctionRow.entry.excluded && correctionRow.usesQuestionnaire && correctionRow.entry.status === "done"
                            text: correctionRow.entry.tiersTemps ? "✔ Correction 1/3 temps appliquée" : "⏱ Appliquer correction 1/3 temps"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.toggleQuestionnaireTiersTemps(correctionRow.modelData.id)
                          }
                          Button {
                            visible: !correctionRow.entry.excluded && correctionRow.entry.status === "done"
                            text: correctionRow.entry.reviewed ? "✔ Vérifié" : "☐ Marquer vérifié"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.toggleCorrectionReviewed(correctionRow.modelData.id)
                          }
                          Button {
                            visible: !correctionRow.entry.excluded && correctionRow.entry.copyPath === ""
                            text: "🚫 Retirer"
                            bordered: true
                            foreground: root.foreground
                            accent: Color.urgent
                            onClicked: root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), correctionRow.modelData.id, { excluded: true })
                          }
                          Button {
                            visible: correctionRow.entry.excluded
                            text: "↩ Réintégrer"
                            bordered: true
                            foreground: root.foreground
                            accent: root.accent
                            onClicked: root.setCorrectionStudentPatch(root.currentCorrectionsClassId(), correctionRow.modelData.id, { excluded: false })
                          }
                        }
                      }
                    }
                  }

                  Text {
                    visible: root.correctionCopyFeedback !== ""
                    text: root.correctionCopyFeedback
                    color: Qt.darker(root.foreground, 1.3)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }

                  PanelSeparator { foreground: root.foreground; width: parent.width }

                  Row {
                    spacing: Style.spacing.controlGap

                    Button {
                      text: "📄 Générer la page Typst (toutes les corrections)"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Bientôt disponible — en attente du gabarit Typst"
                      onClicked: root.generateCorrectionsTypstPage()
                    }
                    Text {
                      anchors.verticalCenter: parent.verticalCenter
                      visible: root.correctionsTypstFeedback !== ""
                      text: root.correctionsTypstFeedback
                      color: Qt.darker(root.foreground, 1.3)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                    }
                  }
                }
              }

              // ================================================ évaluation

              Column {
                visible: root.activeFeatureTab === "evaluation"
                width: parent.width
                spacing: Style.spacing.huge

                Text {
                  visible: root.activeClass() && root.activeClass().students.length === 0
                  width: parent.width
                  text: "Cette classe n'a aucun élève."
                  color: Color.urgent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }

                Flow {
                  width: parent.width
                  spacing: Style.spacing.huge

                  Column {
                    spacing: Style.spacing.sm

                    Row {
                      spacing: Style.spacing.sm

                      Dropdown {
                        id: evaluationStudentDropdown
                        label: "Élève"
                        options: root.evaluationStudentListOptions()
                        value: root.evaluationStudentDisplayId(root.evaluationStudentId)
                        foreground: root.foreground
                        background: root.background
                        accent: root.accent
                        fontFamily: root.fontFamily
                        onChanged: function(value) { root.selectEvaluationStudent(value) }
                      }

                      Item {
                        width: absentButton.width
                        height: evaluationStudentDropdown.height
                        visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null

                        Button {
                          id: absentButton
                          anchors.bottom: parent.bottom
                          text: root.evaluationAbsent() ? "🟥 Absent(e)" : "⬜ Absent(e)"
                          bordered: true
                          foreground: root.foreground
                          accent: root.accent
                          tooltipText: "Coché : l'élève apparaît « ABS » dans l'export CSV et 🟥 dans la liste, et n'est pas compté dans les copies à corriger"
                          onClicked: root.toggleEvaluationAbsent()
                        }
                      }
                    }

                    Text {
                      visible: root.activeClass() !== null && root.activeEvaluationGrid() !== null
                      text: root.evaluationCountsText()
                      color: root.foreground
                      opacity: 0.8
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }

                  // Groupe (Gabriel, 2026-10-06 as "Binôme", generalized 2026-11-15)
                  // — see evaluationGroupAddOptions().
                  Dropdown {
                    id: evaluationGroupAddDropdown
                    visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null
                    label: root.evaluationGroupIds().length ? "👥 Ajouter au groupe" : "👥 Mettre en groupe avec"
                    options: root.evaluationGroupAddOptions()
                    value: ""
                    foreground: root.foreground
                    background: root.background
                    accent: root.accent
                    fontFamily: root.fontFamily
                    // Dropdown assigns `value` itself on pick — restore it
                    // so the list is ready for the next addition (and a
                    // canceled "Associer ?" leaves nothing displayed).
                    onChanged: function(picked) {
                      value = Qt.binding(function() { return "" })
                      root.addToEvaluationGroup(picked)
                    }
                  }

                  Dropdown {
                    visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null && root.evaluationGroupIds().length > 0
                    label: "👥 Retirer du groupe"
                    options: root.evaluationGroupRemoveOptions()
                    value: ""
                    foreground: root.foreground
                    background: root.background
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onChanged: function(picked) {
                      value = Qt.binding(function() { return "" })
                      root.removeFromEvaluationGroup(picked)
                    }
                  }

                  Dropdown {
                    id: evaluationGridDropdown
                    label: "Type de tableau"
                    options: CompetencyGrids.GRIDS.filter(function(g) { return !g.correctionsOnly }).map(function(g) { return { value: g.id, label: g.name } })
                    value: root.evaluationGridId
                    foreground: root.foreground
                    background: root.background
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onChanged: function(value) { root.selectEvaluationGrid(value) }
                  }

                  // One intitulé per (classe, type de tableau) — shared by
                  // every student evaluated on it, not retyped per student.
                  Column {
                    spacing: Style.spacing.xxs
                    Text {
                      text: "Intitulé de l'évaluation"
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      font.bold: true
                    }
                    TextField {
                      id: evaluationIntituleField
                      width: Style.space(320)
                      foreground: root.foreground
                      accent: root.accent
                      placeholderText: "ex. Devoir sur table n°2"
                      onTextChanged: root.queueEvaluationFieldsPersist()
                    }
                  }

                  Dropdown {
                    visible: root.activeEvaluationGrid() !== null
                    label: "Barème"
                    width: Style.space(100)
                    options: CompetencyGrids.BAREME_TOTALS.slice().reverse().map(function(t) { return { value: String(t), label: "/ " + t } })
                    value: String(root.evaluationBaremeTotal())
                    foreground: root.foreground
                    background: root.background
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onChanged: function(v) { root.setEvaluationBaremeTotal(v) }
                  }

                  // Wrapped in a plain Item, same pattern as "🪄 Générer
                  // l'appréciation" elsewhere in this file — a Flow doesn't
                  // allow anchoring its own direct children (breaks the
                  // Flow's positioning entirely, not just this button), so
                  // the anchor goes on an inner Item instead.
                  Item {
                    width: evalWeightsButton.implicitWidth
                    height: evaluationGridDropdown.implicitHeight
                    visible: root.activeEvaluationGrid() !== null
                    Button {
                      id: evalWeightsButton
                      anchors.bottom: parent.bottom
                      text: "⚖️ Répartir les points par critère"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.openEvaluationWeightsPopover()
                    }
                  }

                  Item {
                    width: evalGradesCsvButton.implicitWidth
                    height: evaluationGridDropdown.implicitHeight
                    visible: root.activeEvaluationGrid() !== null
                    Button {
                      id: evalGradesCsvButton
                      anchors.bottom: parent.bottom
                      text: "📊 Exporter les notes de la classe (.csv)"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.exportEvaluationGradesCsv()
                    }
                  }

                  Item {
                    width: classEvalPdfButton.implicitWidth
                    height: evaluationGridDropdown.implicitHeight
                    visible: root.activeEvaluationGrid() !== null
                    Button {
                      id: classEvalPdfButton
                      anchors.bottom: parent.bottom
                      text: "📑 Exporter toutes les fiches corrigées (.pdf)"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.exportClassEvaluationPdf()
                    }
                  }
                }

                Text {
                  visible: root.evalGradesCsvExportedPath !== ""
                  width: parent.width
                  text: "Notes exportées : " + root.evalGradesCsvExportedPath
                  color: root.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WrapAnywhere
                  textFormat: Text.PlainText
                }

                Text {
                  visible: root.classEvalPdfExportedPath !== ""
                  width: parent.width
                  text: "Fiches exportées : " + root.classEvalPdfExportedPath
                  color: root.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WrapAnywhere
                  textFormat: Text.PlainText
                }

                Text {
                  visible: root.classEvalPdfExportError !== ""
                  width: parent.width
                  text: root.classEvalPdfExportError
                  color: Color.urgent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                  textFormat: Text.PlainText
                }

                Text {
                  visible: root.activeClass() && root.activeClass().students.length > 0 && root.evaluationStudentId === ""
                  text: "Sélectionnez un élève pour afficher/éditer sa grille."
                  color: Qt.darker(root.foreground, 1.5)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                }

                // Mode dictée (Gabriel, 2026-12-06) — see the "Mode dictée"
                // block in the functions above.
                Column {
                  visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null
                  width: parent.width
                  spacing: Style.spacing.xxs

                  Text {
                    text: "Dictée"
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Row {
                    spacing: Style.spacing.controlGap

                    Button {
                      visible: root.voxtypeAvailable
                      text: root.dicteeRecState === "recording" ? "⏹ Arrêter la prise"
                          : root.dicteeRecState === "transcribing" ? "⏳ Transcription…"
                          : "🎙 Dicter"
                      enabled: root.dicteeRecState !== "transcribing" && !root.dicteeAnalyzing
                      bordered: true
                      foreground: root.foreground
                      accent: root.dicteeRecState === "recording" ? Color.urgent : root.accent
                      tooltipText: "Enregistre vos remarques à voix haute (Voxtype) ; chaque prise s'ajoute à la suite de la transcription de cette copie"
                      onClicked: root.dicteeRecState === "recording" ? root.stopDictee() : root.startDictee()
                    }
                    Button {
                      visible: root.dicteeRecState !== ""
                      text: "✗ Annuler la prise"
                      bordered: true
                      foreground: root.foreground
                      accent: Color.urgent
                      onClicked: root.cancelDictee()
                    }
                    Button {
                      text: root.dicteeAnalyzing ? "Analyse en cours…" : "🧠 Analyser la dictée"
                      enabled: !root.dicteeAnalyzing && root.dicteeRecState === ""
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "L'agent lit la transcription (pas la copie) et propose : niveaux de la grille (en orange, à valider), appréciation et exercices de remédiation"
                      onClicked: root.requestDicteeAnalysis()
                    }
                    Button {
                      text: root.dicteeExpanded ? "▴ Masquer la transcription" : "📝 Transcription (" + root.dicteeWordCount() + " mots)"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Afficher/modifier la transcription — vous pouvez aussi y taper vos remarques au lieu de dicter"
                      onClicked: root.dicteeExpanded = !root.dicteeExpanded
                    }
                  }

                  Text {
                    visible: root.dicteeError !== ""
                    width: parent.width
                    text: root.dicteeError
                    color: Color.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }
                  Text {
                    visible: root.dicteeAnalyzeError !== ""
                    width: parent.width
                    text: root.dicteeAnalyzeError
                    color: Color.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }
                  Text {
                    visible: root.dicteeAnalyzeInfo !== ""
                    width: parent.width
                    text: root.dicteeAnalyzeInfo
                    color: Qt.darker(root.foreground, 1.3)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }

                    Rectangle {
                      id: dicteeBox
                      visible: root.dicteeExpanded
                      width: parent.width
                      height: Style.space(140)
                      radius: Style.cornerRadius
                      color: Style.normalFillFor(root.foreground, root.accent)
                      border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                      border.width: 1
                      clip: true

                      ScrollView {
                        anchors.fill: parent
                        anchors.margins: Style.space(6)
                        clip: true
                        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                        TextArea {
                          id: evaluationDicteeField
                          wrapMode: TextArea.Wrap
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.body
                          background: null
                          placeholderText: "Remarques sur la copie…"
                          onTextChanged: root.queueEvaluationFieldsPersist()
                        }
                      }
                    }
                }

                Column {
                  id: evalTable
                  visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null
                  width: parent.width
                  spacing: Style.spacing.xs

                  Row {
                    width: parent.width
                    spacing: Style.spacing.xs

                    Text {
                      width: parent.width - root.evalCellsTotalWidth
                      text: "Critères"
                      font.bold: true
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }
                    Repeater {
                      model: CompetencyGrids.COLUMNS
                      delegate: Text {
                        required property string modelData
                        width: root.evalCellColWidth
                        text: modelData
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        font.bold: true
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }

                  Repeater {
                    model: root.activeEvaluationGrid() ? root.activeEvaluationGrid().rows : []
                    delegate: Column {
                      id: rowRoot
                      required property var modelData
                      required property int index
                      width: evalTable.width

                      Rectangle {
                        visible: !rowRoot.modelData.checkable
                        width: parent.width
                        height: sectionText.implicitHeight + Style.space(8)
                        radius: Style.cornerRadius
                        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.06)

                        Text {
                          id: sectionText
                          anchors.left: parent.left
                          anchors.leftMargin: Style.space(6)
                          anchors.right: parent.right
                          anchors.verticalCenter: parent.verticalCenter
                          text: rowRoot.modelData.text
                          font.bold: true
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          wrapMode: Text.WordWrap
                          textFormat: Text.PlainText
                        }
                      }

                      Row {
                        width: parent.width
                        visible: rowRoot.modelData.checkable
                        spacing: Style.spacing.xs

                        Text {
                          width: parent.width - root.evalCellsTotalWidth
                          text: (rowRoot.modelData.level > 1 ? "    " : "") + rowRoot.modelData.text
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          wrapMode: Text.WordWrap
                          textFormat: Text.PlainText
                        }

                        Repeater {
                          model: 4
                          delegate: Rectangle {
                            id: cell
                            required property int index
                            width: root.evalCellColWidth
                            height: Style.space(28)
                            radius: Style.cornerRadius
                            property bool checked: root.evaluationCheckedCol(rowRoot.index) === cell.index
                            // Dictée agent's pending proposal (orange "?").
                            property bool proposed: root.evaluationProposedCol(rowRoot.index) === cell.index
                            color: cell.checked
                              ? Qt.rgba(root.accent.r, root.accent.g, root.accent.b, 0.18)
                              : cell.proposed
                                ? Qt.rgba(root.dicteeProposalColor.r, root.dicteeProposalColor.g, root.dicteeProposalColor.b, 0.18)
                                : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.04)
                            border.color: cell.proposed ? root.dicteeProposalColor : Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                            border.width: cell.proposed ? 2 : 1

                            Text {
                              anchors.centerIn: parent
                              text: cell.checked ? (cell.proposed ? "X ?" : "X") : (cell.proposed ? "?" : "")
                              font.bold: true
                              color: cell.proposed ? root.dicteeProposalColor : root.accent
                              font.family: root.fontFamily
                              font.pixelSize: Style.font.body
                            }

                            MouseArea {
                              anchors.fill: parent
                              cursorShape: Qt.PointingHandCursor
                              onClicked: root.setEvaluationCheck(rowRoot.index, cell.index)
                            }
                          }
                        }
                      }
                    }
                  }
                }

                Column {
                  visible: root.evaluationStudentId !== "" && root.evaluationProposalRows().length > 0
                  width: parent.width
                  spacing: Style.spacing.xxs

                  Text {
                    width: parent.width
                    text: "Niveaux proposés par l'agent (cases orange « ? ») — cliquez une case de la ligne pour trancher, ou validez tout :"
                    color: root.dicteeProposalColor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                    wrapMode: Text.WordWrap
                  }

                  Repeater {
                    model: root.evaluationProposalRows()
                    delegate: Text {
                      required property var modelData
                      width: parent ? parent.width : 0
                      text: "• " + modelData.text + " → " + modelData.level
                        + (modelData.previous ? " (vous : " + modelData.previous + ")" : "")
                        + (modelData.justification ? " — " + modelData.justification : "")
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.WordWrap
                      textFormat: Text.PlainText
                    }
                  }

                  Row {
                    spacing: Style.spacing.controlGap
                    Button {
                      text: "✅ Valider les niveaux proposés"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.acceptDicteeChecks()
                    }
                    Button {
                      text: "✗ Ignorer"
                      bordered: true
                      foreground: root.foreground
                      accent: Color.urgent
                      onClicked: root.dismissDicteeChecks()
                    }
                  }
                }

                Column {
                  visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null
                  width: parent.width
                  spacing: Style.spacing.xxs

                  Text {
                    text: "Appréciation"
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Rectangle {
                    width: parent.width
                    height: Style.space(160)
                    radius: Style.cornerRadius
                    color: Style.normalFillFor(root.foreground, root.accent)
                    border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                    border.width: 1
                    clip: true

                    ScrollView {
                      anchors.fill: parent
                      anchors.margins: Style.space(6)
                      clip: true
                      ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                      TextArea {
                        id: evaluationAppreciationField
                        wrapMode: TextArea.Wrap
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        background: null
                        placeholderText: "Appréciation pour cet élève…"
                        onTextChanged: {
                          root.queueEvaluationFieldsPersist()
                          root.requestEvalSpellcheck(text)
                        }
                      }
                    }
                  }

                  // Local spellcheck (hunspell, offline) — one chip per
                  // misspelled word; click for suggestions, click a
                  // suggestion to replace every occurrence of that word.
                  Flow {
                    visible: root.spellcheckAvailable && root.evalMisspelledWords.length > 0
                    width: parent.width
                    spacing: Style.spacing.xs

                    Text {
                      // No anchors here — see the "QML Flow-anchors gotcha"
                      // memory, same mistake fixed elsewhere in this tab
                      // 2026-10-01: a direct Flow child can't be anchored at
                      // all (confirmed live in journalctl, repeated "Cannot
                      // specify anchors for items inside Flow" warnings
                      // exactly matching Gabriel's "tout a disparu" report,
                      // 2026-10-02). Flow top-aligns by default, fine here
                      // since this label and the chips are similar height.
                      text: "Orthographe :"
                      color: Qt.darker(root.foreground, 1.4)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }

                    Repeater {
                      model: root.evalMisspelledWords
                      delegate: Rectangle {
                        id: spellChip
                        required property string modelData
                        radius: Style.cornerRadius
                        width: spellChipText.implicitWidth + Style.space(16)
                        height: spellChipText.implicitHeight + Style.space(6)
                        color: Qt.rgba(Color.urgent.r, Color.urgent.g, Color.urgent.b, 0.12)
                        border.color: Qt.rgba(Color.urgent.r, Color.urgent.g, Color.urgent.b, 0.4)
                        border.width: 1

                        Text {
                          id: spellChipText
                          anchors.centerIn: parent
                          text: spellChip.modelData
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          textFormat: Text.PlainText
                        }

                        MouseArea {
                          anchors.fill: parent
                          cursorShape: Qt.PointingHandCursor
                          onClicked: {
                            root.requestEvalSuggestions(spellChip.modelData)
                            evalSpellSuggestMenu.targetWord = spellChip.modelData
                            evalSpellSuggestMenu.popup()
                          }
                        }
                      }
                    }

                    Menu {
                      id: evalSpellSuggestMenu
                      property string targetWord: ""
                      readonly property bool resultReady: !root.evalSuggestBusy && root.evalSuggestWord === targetWord

                      MenuItem {
                        visible: !evalSpellSuggestMenu.resultReady
                        enabled: false
                        text: "Recherche de suggestions…"
                      }
                      MenuItem {
                        visible: evalSpellSuggestMenu.resultReady && root.evalSuggestions.length === 0
                        enabled: false
                        text: "Aucune suggestion"
                      }
                      Repeater {
                        model: evalSpellSuggestMenu.resultReady ? root.evalSuggestions : []
                        MenuItem {
                          required property string modelData
                          text: modelData
                          onTriggered: root.applyEvalSuggestion(evalSpellSuggestMenu.targetWord, modelData)
                        }
                      }
                    }
                  }
                }

                Column {
                  visible: root.evaluationStudentId !== "" && root.evaluationProposal() !== null && root.evaluationProposal().appreciation !== ""
                  width: parent.width
                  spacing: Style.spacing.xxs

                  Text {
                    width: parent.width
                    text: "Appréciation proposée par l'agent (la vôtre, ci-dessus, n'a pas été touchée) :"
                    color: root.dicteeProposalColor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                    wrapMode: Text.WordWrap
                  }

                  Rectangle {
                    width: parent.width
                    height: proposalText_appreciation.implicitHeight + Style.space(12)
                    radius: Style.cornerRadius
                    color: Qt.rgba(root.dicteeProposalColor.r, root.dicteeProposalColor.g, root.dicteeProposalColor.b, 0.08)
                    border.color: root.dicteeProposalColor
                    border.width: 1

                    Text {
                      id: proposalText_appreciation
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.top: parent.top
                      anchors.margins: Style.space(6)
                      text: root.evaluationProposal() ? root.evaluationProposal().appreciation : ""
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      wrapMode: Text.WordWrap
                      textFormat: Text.PlainText
                    }
                  }

                  Row {
                    spacing: Style.spacing.controlGap
                    Button {
                      text: "↺ Remplacer le texte actuel"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.acceptDicteeText("appreciation")
                    }
                    Button {
                      text: "✗ Ignorer"
                      bordered: true
                      foreground: root.foreground
                      accent: Color.urgent
                      onClicked: root.dismissDicteeText("appreciation")
                    }
                  }
                }

                Column {
                  visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null
                  width: parent.width
                  spacing: Style.spacing.xxs

                  Text {
                    text: "Exercices de remédiation (non exportés)"
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Rectangle {
                    width: parent.width
                    height: Style.space(120)
                    radius: Style.cornerRadius
                    color: Style.normalFillFor(root.foreground, root.accent)
                    border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                    border.width: 1
                    clip: true

                    ScrollView {
                      anchors.fill: parent
                      anchors.margins: Style.space(6)
                      clip: true
                      ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                      TextArea {
                        id: evaluationRemediationField
                        wrapMode: TextArea.Wrap
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        background: null
                        placeholderText: "Exercices de remédiation…"
                        onTextChanged: root.queueEvaluationFieldsPersist()
                      }
                    }
                  }
                }

                Column {
                  visible: root.evaluationStudentId !== "" && root.evaluationProposal() !== null && root.evaluationProposal().remediation !== ""
                  width: parent.width
                  spacing: Style.spacing.xxs

                  Text {
                    width: parent.width
                    text: "Exercices proposés par l'agent (les vôtres, ci-dessus, n'ont pas été touchés) :"
                    color: root.dicteeProposalColor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                    wrapMode: Text.WordWrap
                  }

                  Rectangle {
                    width: parent.width
                    height: proposalText_remediation.implicitHeight + Style.space(12)
                    radius: Style.cornerRadius
                    color: Qt.rgba(root.dicteeProposalColor.r, root.dicteeProposalColor.g, root.dicteeProposalColor.b, 0.08)
                    border.color: root.dicteeProposalColor
                    border.width: 1

                    Text {
                      id: proposalText_remediation
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.top: parent.top
                      anchors.margins: Style.space(6)
                      text: root.evaluationProposal() ? root.evaluationProposal().remediation : ""
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      wrapMode: Text.WordWrap
                      textFormat: Text.PlainText
                    }
                  }

                  Row {
                    spacing: Style.spacing.controlGap
                    Button {
                      text: "↺ Remplacer le texte actuel"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: root.acceptDicteeText("remediation")
                    }
                    Button {
                      text: "✗ Ignorer"
                      bordered: true
                      foreground: root.foreground
                      accent: Color.urgent
                      onClicked: root.dismissDicteeText("remediation")
                    }
                  }
                }

                Column {
                  visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null
                  width: parent.width
                  spacing: Style.spacing.xxs

                  Text {
                    text: "Exercice de correction"
                    color: Qt.darker(root.foreground, 1.4)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Text {
                    width: parent.width
                    text: "Consignes de correction réutilisables d'une copie à l'autre — exportées sous « Exercice de correction », après l'Appréciation si elle est remplie."
                    color: Qt.darker(root.foreground, 1.5)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    wrapMode: Text.WordWrap
                  }

                  Repeater {
                    model: root.evaluationComments()
                    delegate: Row {
                      id: commentRow
                      required property var modelData
                      width: parent ? parent.width : 0
                      spacing: Style.spacing.sm

                      // Per-copy edit (Gabriel, 2026-10-27): rewords this
                      // comment for THIS copy only, the bank is untouched.
                      property bool editing: false

                      Text {
                        visible: !commentRow.editing
                        width: parent.width - commentButtons.width - Style.spacing.sm
                        text: "☐ " + commentRow.modelData.text
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        textFormat: Text.PlainText
                        wrapMode: Text.WordWrap
                      }

                      TextField {
                        id: commentEditField
                        visible: commentRow.editing
                        width: parent.width - commentButtons.width - Style.spacing.sm
                        foreground: root.foreground
                        accent: root.accent
                        Keys.onReturnPressed: { root.editEvalComment(commentRow.modelData.id, text); commentRow.editing = false }
                        Keys.onEnterPressed: { root.editEvalComment(commentRow.modelData.id, text); commentRow.editing = false }
                        Keys.onEscapePressed: commentRow.editing = false
                      }

                      Row {
                        id: commentButtons
                        spacing: Style.spacing.xs

                        Button {
                          visible: !commentRow.editing
                          text: "✏ Modifier"
                          bordered: true
                          foreground: root.foreground
                          accent: root.accent
                          tooltipText: "Reformule ce commentaire pour cette copie uniquement (la banque n'est pas modifiée)"
                          onClicked: { commentEditField.text = commentRow.modelData.text; commentRow.editing = true; commentEditField.forceActiveFocus() }
                        }
                        Button {
                          visible: commentRow.editing
                          text: "✔ Valider"
                          bordered: true
                          foreground: root.foreground
                          accent: root.accent
                          onClicked: { root.editEvalComment(commentRow.modelData.id, commentEditField.text); commentRow.editing = false }
                        }
                        Button {
                          visible: commentRow.editing
                          text: "Annuler"
                          bordered: true
                          foreground: root.foreground
                          accent: root.accent
                          onClicked: commentRow.editing = false
                        }
                        Button {
                          id: removeBtn
                          visible: !commentRow.editing
                          text: "Supprimer"
                          bordered: true
                          foreground: root.foreground
                          accent: Color.urgent
                          onClicked: root.removeEvalComment(commentRow.modelData.id)
                        }
                      }
                    }
                  }

                  TextField {
                    id: evaluationCommentDraftField
                    width: parent.width
                    placeholderText: "Nouveau commentaire…"
                    foreground: root.foreground
                    accent: root.accent
                    Keys.onReturnPressed: root.addEvalComment()
                    Keys.onEnterPressed: root.addEvalComment()
                  }

                  Row {
                    spacing: Style.spacing.controlGap

                    Button {
                      text: "➕ Ajouter"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Ajoute ce texte comme commentaire pour cet élève uniquement"
                      onClicked: root.addEvalComment()
                    }
                    Button {
                      text: "💾 Enregistrer dans la banque"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Ajoute ce texte pour cet élève ET l'enregistre, avec un tag, pour le réutiliser plus tard"
                      onClicked: root.openEvalCommentTagPopover()
                    }
                    Button {
                      text: "📚 Insérer depuis la banque"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Parcourir/filtrer les commentaires déjà enregistrés"
                      onClicked: root.openEvalCommentBankPopover()
                    }
                  }
                }

                Column {
                  visible: root.evaluationStudentId !== "" && root.activeEvaluationGrid() !== null
                  spacing: Style.spacing.xxs

                  Row {
                    spacing: Style.spacing.xs

                    // Toujours la somme des points × palier cochés (jamais
                    // une valeur stockée/éditable à la main) — Gabriel,
                    // 2026-10-01. Changer le résultat passe par "⚖️ Répartir
                    // les points par critère" ci-dessus, pas par ce champ.
                    Text {
                      anchors.verticalCenter: parent.verticalCenter
                      text: "Note : " + (root.evaluationComputedNote() || "—") + " / " + root.evaluationBaremeTotal()
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: true
                    }

                    Button {
                      anchors.verticalCenter: parent.verticalCenter
                      visible: root.evaluationBaseNote() !== ""
                      text: root.evaluationTiersTemps() ? "✔ 1/3 temps appliqué (" + root.evaluationBaseNote() + " avant)" : "⏱ Appliquer 1/3 temps"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Rend à l'élève 15 % de ses points perdus : note + 0,15 × (barème − note), arrondi au demi-point — même calcul que l'onglet Corrections"
                      onClicked: root.toggleEvaluationTiersTemps()
                    }

                    Button {
                      anchors.verticalCenter: parent.verticalCenter
                      text: root.evalCheckingAppreciation ? "Vérification…" : "✓ Vérifier l'orthographe et la syntaxe"
                      bordered: true
                      enabled: !root.evalCheckingAppreciation
                      foreground: root.foreground
                      accent: root.accent
                      tooltipText: "Relit le texte actuel de l'Appréciation ci-dessus, sans le modifier"
                      onClicked: root.requestCheckAppreciation()
                    }
                  }

                  Text {
                    visible: root.evalCheckError !== ""
                    width: Style.space(320)
                    text: root.evalCheckError
                    color: Color.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }

                  Text {
                    visible: root.evalCheckResult !== ""
                    width: Style.space(420)
                    text: root.evalCheckResult
                    color: root.evalCheckResult === "RAS" ? Qt.darker(root.foreground, 1.4) : root.accent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }

                  Button {
                    visible: root.evalCheckResult !== "" && root.evalCheckResult !== "RAS"
                    text: root.evalApplyingFixes ? "Application…" : "✅ Appliquer les corrections"
                    bordered: true
                    enabled: !root.evalApplyingFixes
                    foreground: root.foreground
                    accent: root.accent
                    tooltipText: "Réécrit l'Appréciation ci-dessus en corrigeant uniquement les fautes listées ci-dessus"
                    onClicked: root.requestApplyAppreciationFixes()
                  }

                  Text {
                    visible: root.evalApplyFixesError !== ""
                    width: Style.space(320)
                    text: root.evalApplyFixesError
                    color: Color.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                  }
                }

                Row {
                  visible: root.evaluationStudentId !== ""
                  spacing: Style.spacing.controlGap

                  Button {
                    text: "📋 Copier le code Typst"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.copyEvaluationTypst()
                  }
                  Button {
                    text: "📋 Copier le code markdown"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.copyEvaluationMarkdown()
                  }
                  Button {
                    text: "📄 Exporter en PDF"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.exportEvaluationPdf()
                  }
                  Button {
                    text: "🗑 Réinitialiser cet élève"
                    bordered: true
                    foreground: root.foreground
                    accent: Color.urgent
                    onClicked: root.requestResetEvaluationStudent()
                  }
                  Button {
                    text: "🗑 Réinitialiser la classe"
                    bordered: true
                    foreground: root.foreground
                    accent: Color.urgent
                    onClicked: root.requestResetEvaluationClass()
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: root.evalCopyFeedback !== ""
                    text: root.evalCopyFeedback
                    color: Qt.darker(root.foreground, 1.3)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                }

                Text {
                  visible: root.evalPdfExportedPath !== ""
                  width: parent.width
                  text: "Grille exportée : " + root.evalPdfExportedPath
                  color: root.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WrapAnywhere
                  textFormat: Text.PlainText
                }

                Text {
                  visible: root.evalPdfExportError !== ""
                  width: parent.width
                  text: root.evalPdfExportError
                  color: Color.urgent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                  textFormat: Text.PlainText
                }
              }

              // ======================================= assistant de correction

              Column {
                visible: root.activeFeatureTab === "assistant"
                width: parent.width
                spacing: Style.spacing.huge

                Text {
                  text: "Assistant de correction"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                }

                Text {
                  width: parent.width
                  text: "Un outil de soutien, pas une correction automatique : il ne propose ni note ni appréciation, seulement des observations ponctuelles sur une copie — à vous de lire et juger. Lecture seule, n'écrit jamais rien sur la copie elle-même."
                  color: Qt.darker(root.foreground, 1.4)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                }

                Column {
                  width: parent.width
                  spacing: Style.spacing.xxs
                  Text { text: "Copie à analyser (PDF ou PNG)"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                  TextField {
                    id: assistantCopyField
                    width: parent.width
                    text: root.assistantCopyPath
                    placeholderText: "chemin du fichier .pdf ou .png…"
                    foreground: root.foreground
                    accent: root.accent
                    maximumLength: 2000
                    onTextChanged: root.assistantCopyPath = text
                  }
                }

                Column {
                  width: parent.width
                  spacing: Style.spacing.xs
                  Text { text: "Éléments de repérage"; color: Qt.darker(root.foreground, 1.4); font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }

                  Toggle {
                    width: parent.width
                    label: "Statistiques des fautes d'expression écrite par type"
                    checked: root.assistantCheckFautes
                    foreground: root.foreground
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onClicked: root.assistantCheckFautes = !root.assistantCheckFautes
                  }
                  Toggle {
                    width: parent.width
                    label: "Extraction du plan détaillé (problématique, axes, sous-parties)"
                    checked: root.assistantCheckPlan
                    foreground: root.foreground
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onClicked: root.assistantCheckPlan = !root.assistantCheckPlan
                  }
                  Toggle {
                    width: parent.width
                    label: "Analyse de la mise en page"
                    checked: root.assistantCheckMiseEnPage
                    foreground: root.foreground
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onClicked: root.assistantCheckMiseEnPage = !root.assistantCheckMiseEnPage
                  }
                  Toggle {
                    width: parent.width
                    label: "Analyse de l'introduction et de la conclusion"
                    checked: root.assistantCheckIntroConclusion
                    foreground: root.foreground
                    accent: root.accent
                    fontFamily: root.fontFamily
                    onClicked: root.assistantCheckIntroConclusion = !root.assistantCheckIntroConclusion
                  }
                }

                Row {
                  spacing: Style.spacing.controlGap
                  Button {
                    text: root.assistantRunning ? "Analyse en cours…" : "🔎 Lancer l'analyse"
                    bordered: true
                    enabled: !root.assistantRunning
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.requestRunCorrectionAssistant()
                  }
                  Button {
                    visible: root.assistantResult !== ""
                    text: "📋 Copier le résultat"
                    bordered: true
                    foreground: root.foreground
                    accent: root.accent
                    onClicked: root.copyAssistantResult()
                  }
                  Text {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: root.assistantCopyFeedback !== ""
                    text: root.assistantCopyFeedback
                    color: Qt.darker(root.foreground, 1.3)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                }

                Text {
                  visible: root.assistantError !== ""
                  width: parent.width
                  text: root.assistantError
                  color: Color.urgent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                  textFormat: Text.PlainText
                }

                // Résultat — défilant, hauteur bornée plutôt qu'illimitée
                // (un relevé de fautes détaillé sur une longue copie peut
                // être long) : même esprit que les autres zones de texte
                // défilantes de ce fichier.
                Rectangle {
                  visible: root.assistantResult !== "" || root.assistantRunning
                  width: parent.width
                  height: Style.space(320)
                  radius: Style.cornerRadius
                  color: Style.normalFillFor(root.foreground, root.accent)
                  border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.3)
                  border.width: 1
                  clip: true

                  ScrollView {
                    id: assistantResultScroll
                    anchors.fill: parent
                    anchors.margins: Style.space(10)
                    clip: true
                    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                    Text {
                      width: assistantResultScroll.availableWidth
                      text: root.assistantRunning ? "Analyse en cours…" : root.assistantResult
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      wrapMode: Text.WordWrap
                      textFormat: Text.PlainText
                    }
                  }
                }
              }

              // ============================================== questionnaire

              QcmTab {
                visible: root.activeFeatureTab === "questionnaire"
                width: parent.width
                classId: root.activeClass() ? root.activeClass().id : ""
                className: root.activeClass() ? root.activeClass().name : ""
                students: root.activeClass() ? root.activeClass().students : []
                stateDir: root.stateDir
                homeDir: root.homeDir
                foreground: root.foreground
                background: root.background
                accent: root.accent
                fontFamily: root.fontFamily
              }

              // ================================================= exercices

              Column {
                visible: root.activeFeatureTab === "exercices"
                width: parent.width
                spacing: Style.spacing.sm

                Text {
                  text: "Générateur d'exercices — à venir"
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  font.bold: true
                }
                Text {
                  width: parent.width
                  text: "Cette fonctionnalité arrivera dans une prochaine version, une fois la base d'exercices (classés par niveau et difficulté) constituée."
                  color: Qt.darker(root.foreground, 1.4)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  wrapMode: Text.WordWrap
                }
              }
            }
          }
          }
        }
      }

      // ---------------------------------------------------------- overlays

      ClassSettingsPopover {
        zoom: root.popoverZoom
        onZoomChangeRequested: function(z) { root.setPopoverZoom(z) }
        id: classSettingsPopover
        anchors.fill: parent
        opened: root.classSettingsOpen
        classes: root.classes
        importing: root.classImporting
        importError: root.classImportError
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCreateRequested: function(name, path) { root.requestCreateClass(name, path) }
        onDeleteRequested: function(classId) { root.requestDeleteClass(classId) }
        onCanceled: root.closeClassSettings()
      }

      SyncSettingsPopover {
        anchors.fill: parent
        opened: root.syncSettingsOpen
        currentDir: root.syncDir
        currentAgentPath: root.agentPath
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onDirConfirmed: function(dir) { root.confirmSyncDir(dir) }
        onDirCleared: root.clearSyncDir()
        onAgentConfirmed: function(path) { root.setAgentPath(path) }
        onCanceled: root.closeSyncSettings()
      }

      IncompatibilityPopover {
        anchors.fill: parent
        opened: root.incompatOpen
        students: root.activeClass() ? root.activeClass().students : []
        incompatibilities: root.activeClass() ? root.activeClass().incompatibilities : []
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onSetAdded: function(studentIds) { root.addIncompatibilitySet(studentIds) }
        onSetRemoved: function(index) { root.removeIncompatibilitySet(index) }
        onCanceled: root.closeIncompat()
      }

      DrawExclusionPopover {
        anchors.fill: parent
        opened: root.drawExclusionOpen
        students: root.activeClass() ? root.activeClass().students : []
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onToggled: function(studentId, excluded) { root.setDrawExcluded(studentId, excluded) }
        onCanceled: root.closeDrawExclusion()
      }

      DrawExclusionPopover {
        anchors.fill: parent
        opened: root.groupExclusionOpen
        flag: "groupExcluded"
        title: "Exclure des groupes"
        description: "Les élèves cochés ne seront placés dans aucun groupe généré."
        students: root.activeClass() ? root.activeClass().students : []
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onToggled: function(studentId, excluded) { root.setGroupExcluded(studentId, excluded) }
        onCanceled: root.closeGroupExclusion()
      }


      ArchivesPopover {
        zoom: root.popoverZoom
        onZoomChangeRequested: function(z) { root.setPopoverZoom(z) }
        anchors.fill: parent
        opened: root.archivesPopoverOpen
        entries: root.archiveEntries
        feedback: root.archiveFeedback
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onRestoreRequested: function(file) { root.requestRestoreArchive(file) }
        onCanceled: root.closeArchivesPopover()
      }

      WritingModePopover {
        anchors.fill: parent
        opened: root.correctionWritingPopoverOpen
        mode: root.activeEvaluation() ? root.activeEvaluation().writingMode : root.correctionDraftWritingMode
        exceptionIds: root.activeEvaluation() ? root.activeEvaluation().writingExceptions : root.correctionDraftWritingExceptions
        students: root.activeClass() ? root.activeClass().students : []
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onApplied: function(mode, exceptionIds) { root.applyCorrectionWritingSettings(mode, exceptionIds) }
        onCanceled: root.closeCorrectionWritingSettings()
      }

      CorrectionLogPopover {
        zoom: root.popoverZoom
        onZoomChangeRequested: function(z) { root.setPopoverZoom(z) }
        anchors.fill: parent
        opened: root.correctionLogPopoverStudentId !== ""
        studentLabel: root.correctionLogStudentLabel()
        status: root.correctionLogEntry().status
        log: root.correctionLogEntry().log
        needsReview: root.correctionLogEntry().needsReview
        reviewed: root.correctionLogEntry().reviewed
        error: root.correctionLogEntry().error
        appreciation: root.correctionLogEntry().appreciation
        addendum: root.correctionLogEntry().addendum
        copyPath: root.correctionLogEntry().copyPath
        logItems: root.correctionLogItems()
        logItemStates: root.correctionLogEntry().logItemStates
        reformulating: root.correctionReformulating
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCanceled: root.closeCorrectionLog()
        onReviewedToggled: root.toggleCorrectionReviewed(root.correctionLogPopoverStudentId)
        onAppreciationSaved: function(text) { root.saveCorrectionAppreciation(root.correctionLogPopoverStudentId, text) }
        onAddendumSaved: function(text) { root.saveCorrectionAddendum(root.correctionLogPopoverStudentId, text) }
        onRecorrectRequested: function(addendumText) { root.recorrectWithAddendum(root.correctionLogPopoverStudentId, addendumText) }
        onLogItemStatusChanged: function(index, status, comment) { root.setCorrectionLogItemState(root.correctionLogPopoverStudentId, index, status, comment) }
        onReformulateRequested: root.requestReformulateAppreciation(root.correctionLogPopoverStudentId)
        onCopyOpenRequested: root.openCorrectionCopy(root.correctionLogEntry().copyPath)
      }

      CompetencyGridPopover {
        anchors.fill: parent
        zoom: root.popoverZoom
        onZoomChangeRequested: function(z) { root.setPopoverZoom(z) }
        opened: root.competencyGridPopoverStudentId !== ""
        studentLabel: root.competencyGridPopoverStudentLabel()
        grid: root.competencyGridPopoverGrid()
        checks: root.competencyGridPopoverEntry().competencyChecks
        justifications: root.competencyGridPopoverEntry().competencyJustifications
        doubts: root.competencyGridPopoverEntry().competencyDoubts
        appreciation: root.competencyGridPopoverEntry().appreciation
        bulletsMode: root.evaluationUsesBullets(root.activeEvaluation())
        bullets: root.competencyGridPopoverEntry().commentBullets
        pdfShowAppreciation: root.competencyGridPopoverEntry().pdfShowAppreciation
        pdfShowComments: root.competencyGridPopoverEntry().pdfShowComments
        plan: root.competencyGridPopoverEntry().plan
        pdfShowPlan: root.competencyGridPopoverEntry().pdfShowPlan
        note: root.competencyEffectiveNote(root.competencyGridPopoverStudentId).severe
        liveNote: root.competencyLiveNote(root.competencyGridPopoverStudentId).severe
        hasNoteOverride: root.competencyGridPopoverEntry().noteSevere !== "" || root.competencyGridPopoverEntry().noteBienveillante !== ""
        copyPath: root.competencyGridPopoverEntry().copyPath
        regenerating: root.correctionRunningStudentId !== "" && root.correctionRunningStudentId === root.competencyGridPopoverStudentId
        regeneratingKind: root.competencyRegenKind
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCanceled: root.closeCompetencyGridPopover()
        onCheckChanged: function(rowIndex, colIndex) { root.setCompetencyCheck(rowIndex, colIndex) }
        onAppreciationSaved: function(text) { root.saveCompetencyAppreciation(root.competencyGridPopoverStudentId, text) }
        onNoteSaved: function(note) { root.saveCompetencyNote(root.competencyGridPopoverStudentId, note) }
        onBulletAdded: function(text) { root.addCorrectionCommentBullet(root.competencyGridPopoverStudentId, text) }
        onBulletRemoved: function(id) { root.removeCommentBullet(root.competencyGridPopoverStudentId, id) }
        onBulletBanked: function(id) { root.validateCommentBullet(root.competencyGridPopoverStudentId, id) }
        onBulletEdited: function(id, text) { root.editCommentBullet(root.competencyGridPopoverStudentId, id, text) }
        onBankInsertRequested: root.openCorrectionCommentBank()
        onPdfFlagChanged: function(field, value) { root.setCommentPdfFlag(root.competencyGridPopoverStudentId, field, value) }
        onSummaryRegenerateRequested: function(maxChars) { root.requestRegenerateCommentSummary(root.competencyGridPopoverStudentId, maxChars) }
        onBulletsRegenerateRequested: function(cap) { root.requestRegenerateCommentBullets(root.competencyGridPopoverStudentId, cap) }
        onResetNoteOverrideRequested: root.resetCompetencyNoteOverride(root.competencyGridPopoverStudentId)
        onCopyOpenRequested: root.openCompetencyGridCopy()
        onExportRequested: function(includeJustifications) { root.requestExportCompetencyPdf(root.competencyGridPopoverStudentId, includeJustifications) }
      }

      QuestionnaireGridPopover {
        zoom: root.popoverZoom
        onZoomChangeRequested: function(z) { root.setPopoverZoom(z) }
        anchors.fill: parent
        opened: root.questionnairePopoverStudentId !== ""
        studentLabel: root.questionnairePopoverStudentLabel()
        columns: root.activeEvaluation() ? root.activeEvaluation().questionnaireColumns : []
        rows: root.activeEvaluation() ? root.activeEvaluation().questionnaireRows : []
        checks: root.questionnairePopoverEntry().questionnaireChecks
        answers: root.questionnairePopoverEntry().questionnaireAnswers
        doubts: root.questionnairePopoverEntry().questionnaireDoubts
        // note = ce qui pré-remplit le champ éditable : la correction
        // manuelle si elle existe, sinon le calcul. liveNote/liveRaw
        // restent toujours le calcul, affichés à côté.
        note: root.questionnairePopoverEntry().noteSevere !== ""
          ? root.questionnairePopoverEntry().noteSevere
          : (root.questionnaireComputed(root.questionnairePopoverStudentId)
            ? String(root.questionnaireComputed(root.questionnairePopoverStudentId).noteLabel).split(" /")[0]
            : "")
        liveNote: root.questionnaireComputed(root.questionnairePopoverStudentId)
          ? root.questionnaireComputed(root.questionnairePopoverStudentId).noteLabel : ""
        liveRaw: root.questionnaireComputed(root.questionnairePopoverStudentId)
          ? root.questionnaireComputed(root.questionnairePopoverStudentId).rawLabel : ""
        tallyLabel: root.questionnaireTallyLabel(root.questionnairePopoverStudentId)
        hasNoteOverride: root.questionnairePopoverEntry().noteSevere !== ""
        missingCount: root.questionnaireMissingCount(root.questionnairePopoverStudentId)
        copyPath: root.questionnairePopoverEntry().copyPath
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCanceled: root.closeQuestionnairePopover()
        onCheckChanged: function(rowIndex, colIndex) { root.setQuestionnaireCheck(rowIndex, colIndex) }
        onNoteSaved: function(note) { root.saveQuestionnaireNote(root.questionnairePopoverStudentId, note) }
        onResetNoteOverrideRequested: root.resetQuestionnaireNoteOverride(root.questionnairePopoverStudentId)
        onCopyOpenRequested: root.openCorrectionCopy(root.questionnairePopoverEntry().copyPath)
        onExportRequested: function(includeDetails) { root.requestExportQuestionnairePdf(root.questionnairePopoverStudentId, includeDetails) }
      }

      CriteriaWeightsPopover {
        zoom: root.popoverZoom
        onZoomChangeRequested: function(z) { root.setPopoverZoom(z) }
        anchors.fill: parent
        opened: root.correctionWeightsPopoverOpen
        grid: root.activeEvaluation() ? CompetencyGrids.findGrid(root.activeEvaluation().gridId) : null
        weights: root.activeEvaluation() ? root.activeEvaluation().criteriaWeights : ({})
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCanceled: root.closeWeightsPopover()
        onWeightChanged: function(rowIndex, points) { root.setCriteriaWeight(rowIndex, points) }
        onResetRequested: root.resetCriteriaWeights()
      }

      CriteriaWeightsPopover {
        zoom: root.popoverZoom
        onZoomChangeRequested: function(z) { root.setPopoverZoom(z) }
        anchors.fill: parent
        opened: root.correctionDraftWeightsPopoverOpen
        grid: root.correctionDraftGridId ? CompetencyGrids.findGrid(root.correctionDraftGridId) : null
        weights: root.correctionDraftWeights
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCanceled: root.closeDraftWeightsPopover()
        onWeightChanged: function(rowIndex, points) { root.setDraftWeight(rowIndex, points) }
        onResetRequested: root.correctionDraftWeights = {}
      }

      CriteriaWeightsPopover {
        zoom: root.popoverZoom
        onZoomChangeRequested: function(z) { root.setPopoverZoom(z) }
        anchors.fill: parent
        opened: root.evaluationWeightsPopoverOpen
        grid: root.activeEvaluationGrid()
        weights: root.evaluationWeights()
        total: root.evaluationBaremeTotal()
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCanceled: root.closeEvaluationWeightsPopover()
        onWeightChanged: function(rowIndex, points) { root.setEvaluationWeight(rowIndex, points) }
        onResetRequested: root.resetEvaluationWeights()
      }

      CommentTagPopover {
        anchors.fill: parent
        opened: root.evalCommentTagPopoverOpen
        existingTags: CommentsBankStore.distinctTags(root.evalCommentsBank)
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCanceled: root.cancelEvalCommentTagPopover()
        onTagPicked: function(tag) { root.confirmEvalCommentTag(tag) }
      }

      CommentBankPopover {
        anchors.fill: parent
        opened: root.evalCommentBankPopoverOpen
        bank: root.evalCommentsBank
        foreground: root.foreground
        background: root.background
        accent: root.accent
        fontFamily: root.fontFamily
        onCanceled: root.cancelEvalCommentBankPopover()
        onCommentPicked: function(entry) { root.insertEvalCommentFromBank(entry) }
        onDeleteConfirmed: function(id) { root.deleteEvalCommentsBankEntry(id) }
        onEditConfirmed: function(id, text) { root.editEvalCommentsBankEntry(id, text) }
      }

      ConfirmDialog {
        anchors.fill: parent
        opened: root.deleteClassPendingId !== ""
        message: "Supprimer la classe \"" + root.pendingDeleteClassName() + "\" ? Cette action est irréversible."
        cancelText: "Annuler"
        confirmText: "Supprimer"
        selectedIndex: 0
        background: root.background
        foreground: root.foreground
        onCanceled: root.cancelDeleteClass()
        onConfirmed: root.confirmDeleteClass()
      }

      ConfirmDialog {
        anchors.fill: parent
        opened: root.resetDrawsConfirmOpen
        message: "Réinitialiser le décompte des tirages pour \"" + (root.activeClass() ? root.activeClass().name : "") + "\" ? L'historique de tous les élèves sera effacé. Cette action est irréversible."
        cancelText: "Annuler"
        confirmText: "Réinitialiser"
        selectedIndex: 0
        background: root.background
        foreground: root.foreground
        onCanceled: root.cancelResetDraws()
        onConfirmed: root.confirmResetDraws()
      }

      ConfirmDialog {
        anchors.fill: parent
        opened: root.correctionReplaceConfirmOpen
        message: "Remplacer l'évaluation en cours pour cette classe par une nouvelle ? Elle sera d'abord archivée dans Dropbox (Correction automatique/archives), d'où tu pourras la restaurer. Si l'archivage échoue, rien n'est remplacé."
        cancelText: "Annuler"
        confirmText: "Remplacer"
        selectedIndex: 0
        background: root.background
        foreground: root.foreground
        onCanceled: root.cancelNewEvaluation()
        onConfirmed: root.confirmNewEvaluation()
      }

      ConfirmDialog {
        anchors.fill: parent
        opened: root.correctionConsignesOverwriteConfirmOpen
        message: "Un fichier consigne.md existe déjà dans ce dossier. L'écraser avec les consignes générées pour cette évaluation ?"
        cancelText: "Annuler"
        confirmText: "Écraser"
        selectedIndex: 0
        background: root.background
        foreground: root.foreground
        onCanceled: root.cancelCorrectionConsignesOverwrite()
        onConfirmed: root.finalizeCorrectionCreation()
      }

      ConfirmDialog {
        anchors.fill: parent
        opened: root.resetEvaluationStudentConfirmOpen
        message: "Réinitialiser l'évaluation \"" + (root.activeEvaluationGrid() ? root.activeEvaluationGrid().name : "") + "\" de " + (root.evaluationStudent() ? Store.studentLabel(root.evaluationStudent()) : "") + " ? Le tableau, l'appréciation et la note de cet élève pour ce type de tableau seront effacés. Cette action est irréversible."
        cancelText: "Annuler"
        confirmText: "Réinitialiser"
        selectedIndex: 0
        background: root.background
        foreground: root.foreground
        onCanceled: root.cancelResetEvaluationStudent()
        onConfirmed: root.confirmResetEvaluationStudent()
      }

      ConfirmDialog {
        anchors.fill: parent
        opened: root.resetEvaluationClassConfirmOpen
        message: "Réinitialiser toutes les évaluations \"" + (root.activeEvaluationGrid() ? root.activeEvaluationGrid().name : "") + "\" de la classe \"" + (root.activeClass() ? root.activeClass().name : "") + "\" ? Le tableau, l'appréciation et la note de CHAQUE élève pour ce type de tableau seront effacés. Cette action est irréversible."
        cancelText: "Annuler"
        confirmText: "Réinitialiser"
        selectedIndex: 0
        background: root.background
        foreground: root.foreground
        onCanceled: root.cancelResetEvaluationClass()
        onConfirmed: root.confirmResetEvaluationClass()
      }

      ConfirmDialog {
        anchors.fill: parent
        opened: root.evaluationPairPendingId !== ""
        message: "Associer " + (root.evaluationStudent() ? Store.studentLabel(root.evaluationStudent()) : "") + " et " + (root._findStudent(root.activeClass(), root.evaluationPairPendingId) ? Store.studentLabel(root._findStudent(root.activeClass(), root.evaluationPairPendingId)) : "") + " en groupe ? Cet élève a déjà une évaluation \"" + (root.activeEvaluationGrid() ? root.activeEvaluationGrid().name : "") + "\" : elle sera remplacée par celle de " + (root.evaluationStudent() ? Store.studentLabel(root.evaluationStudent()) : "") + "."
        cancelText: "Annuler"
        confirmText: "Associer"
        selectedIndex: 0
        background: root.background
        foreground: root.foreground
        onCanceled: root.cancelEvaluationPair()
        onConfirmed: root.confirmEvaluationPair()
      }
    }
  }
}
