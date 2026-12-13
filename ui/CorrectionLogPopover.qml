import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Ui
import "../lib/CorrectionsStore.js" as CorrectionsStore

// "Log" overlay for one student's row in the Corrections table: shows why
// the correction agent flagged (or didn't flag) this copy for review, or
// the run's error message if the correction failed outright. Since
// 2026-09-18: a structured log (one item per line, see
// CorrectionsStore.parseLogItems) renders as individually addressable
// blocks Gabriel can validate/ignore/comment on — an older free-text log
// (written before this format existed) falls back to the original single
// block. Since 2026-12-13: no more Appréciation / Complément blocks (they
// duplicated « Détails ») ; « 🔁 Relancer la lecture » sends the validated
// and commented entries back to the agent for a full re-reading.
Item {
  id: root

  property bool opened: false
  // Popover zoom (shared, persisted by Panel.qml).
  property real zoom: 1.0
  signal zoomChangeRequested(real zoom)
  property string studentLabel: ""
  property string status: "idle" // idle | running | done | error
  property string log: ""
  property bool needsReview: false
  property bool reviewed: false
  property string error: ""
  property string copyPath: ""
  property var logItems: [] // [string, ...] — parsed from `log`, see CorrectionsStore.parseLogItems
  property var logItemStates: ({}) // { "<index>": { status, comment } }
  property int lisibilitePct: -1 // -1 = pas d'estimation (tapuscrit, ancienne correction)
  property color foreground: Color.foreground
  property color background: Color.background
  property color accent: Color.accent
  property color warningColor: "#c98a3a"
  property string fontFamily: Style.font.family

  signal canceled()
  signal reviewedToggled()
  // One log item's triage changed: status is "validated" | "ignored" |
  // "commented" | "pending" (a click on the active button undoes it).
  signal logItemStatusChanged(int index, string status, string comment)
  // Full re-reading of the copy with the validated + commented entries.
  signal relaunchRequested()
  // Opens the copy in the system's default PDF viewer (same as the row's
  // own "👁 Voir la copie" button) — Gabriel tiles it next to this popover
  // himself via Hyprland rather than embedding a PDF renderer here
  // (2026-09-18: rejected an embedded QtWebEngine view as too heavy).
  signal copyOpenRequested()

  readonly property bool hasItemizedLog: root.status === "done" && root.needsReview && root.logItems.length > 0

  function countWithStatus(status) {
    var n = 0
    for (var i = 0; i < root.logItems.length; i++) if (root.itemStateFor(i).status === status) n++
    return n
  }
  readonly property int validatedCount: root.countWithStatus("validated")
  readonly property int ignoredCount: root.countWithStatus("ignored")
  readonly property int commentedCount: root.countWithStatus("commented")
  readonly property int pendingCount: root.logItems.length - root.validatedCount - root.ignoredCount - root.commentedCount

  function itemStateFor(index) {
    var s = root.logItemStates[String(index)]
    return s ? s : { status: "pending", comment: "" }
  }

  function itemColorFor(index) {
    var st = root.itemStateFor(index).status
    if (st === "validated") return root.accent
    if (st === "ignored") return Qt.darker(root.foreground, 1.6)
    if (st === "commented") return root.warningColor
    return root.foreground
  }

  function bodyText() {
    if (root.status === "error") return root.error !== "" ? root.error : "La correction a échoué."
    if (root.status === "running") return "Correction en cours…"
    if (root.status !== "done") return "Cette copie n'a pas encore été corrigée."
    if (root.needsReview) return root.log !== "" ? root.log : "L'agent signale un point à vérifier."
    return "RAS — l'agent n'a rien à signaler sur cette copie."
  }

  function bodyColor() {
    if (root.status === "error") return Color.urgent
    if (root.status === "done" && root.needsReview && !root.reviewed) return root.warningColor
    return Qt.darker(root.foreground, 1.3)
  }

  visible: opened

  Rectangle {
    anchors.fill: parent
    color: Util.alpha(root.background, 0.7)

    MouseArea { anchors.fill: parent; onClicked: root.canceled() }

    BorderSurface {
      id: card
      // GH Classes' own window (Panel.qml's FloatingWindow) is a real,
      // resizable Hyprland window with no maximum size — Gabriel, 2026-09-18,
      // wanted the log editor itself to actually use that space rather than
      // stay capped at a small fixed card regardless of how big the window
      // is. This margin-only sizing lets it fill nearly the whole window.
      width: parent.width - Style.space(40)
      height: parent.height - Style.space(40)
      anchors.centerIn: parent
      color: root.background
      borderSpec: Border.flat(root.accent, Style.normalBorderWidth)
      padding: Style.space(18)
      radius: Style.cornerRadius

      MouseArea { anchors.fill: parent; onClicked: {} }

      ScrollView {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        // Gabriel, 2026-10-21: popover-local zoom (the panel-wide one does not
        // reach popovers) — same scale-transform trick as Panel.qml's
        // zoomWrapper; the wrapper reports the REAL scaled size to the ScrollView.
        Item {
          id: zoomWrapper
          width: zoomColumn.width * root.zoom
          height: zoomColumn.height * root.zoom
          implicitWidth: width
          implicitHeight: height

          Column {
            id: zoomColumn
            width: (card.width - card.contentLeftInset - card.contentRightInset) / root.zoom
            scale: root.zoom
            transformOrigin: Item.TopLeft
            spacing: Style.spacing.lg

            Row {
              layoutDirection: Qt.RightToLeft
              width: parent.width
              spacing: Style.spacing.xs

              Button {
                text: "+"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                onClicked: root.zoomChangeRequested(root.zoom + 0.1)
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(44)
                horizontalAlignment: Text.AlignHCenter
                text: Math.round(root.zoom * 100) + "%"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }
              Button {
                text: "−"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                onClicked: root.zoomChangeRequested(root.zoom - 0.1)
              }
            }

            Text {
              text: "Log — " + root.studentLabel
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              wrapMode: Text.WordWrap
              width: parent.width
              textFormat: Text.PlainText
            }

            Text {
              readonly property string level: CorrectionsStore.lisibiliteLevel(root.lisibilitePct, root.log)
              visible: root.status === "done" && level !== ""
              width: parent.width
              text: (level === "vert" ? "🟢" : level === "jaune" ? "🟡" : "🔴") + " Lisibilité estimée par l'agent : " + root.lisibilitePct + " % des phrases comprises avec certitude"
                + (level === "jaune" && root.lisibilitePct >= CorrectionsStore.LISIBILITE_SEUIL_VERT ? " (au moins un passage majeur ou illisible)" : "")
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              wrapMode: Text.WordWrap
            }

            Button {
              text: "👁 Voir la copie"
              bordered: true
              enabled: root.copyPath !== ""
              foreground: root.foreground
              accent: root.accent
              onClicked: root.copyOpenRequested()
            }

            // ---- simple status line: error / running / not-done / RAS, or
            // the raw text of an older log that predates the itemized format
            Rectangle {
              visible: !root.hasItemizedLog
              width: parent.width
              height: bodyTextItem.implicitHeight + Style.space(16)
              radius: Style.cornerRadius
              color: Qt.rgba(root.bodyColor().r, root.bodyColor().g, root.bodyColor().b, 0.08)
              border.color: Qt.rgba(root.bodyColor().r, root.bodyColor().g, root.bodyColor().b, 0.35)
              border.width: 1

              Text {
                id: bodyTextItem
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(10)
                text: root.bodyText()
                color: root.bodyColor()
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
              }
            }

            // ---- itemized log: one block per point, each individually
            // validated / ignored / commented
            Column {
              visible: root.hasItemizedLog
              width: parent.width
              spacing: Style.spacing.md

              Text { text: "Points relevés"; color: root.foreground; font.family: root.fontFamily; font.pixelSize: Style.font.body; font.bold: true }

              Repeater {
                model: root.logItems
                delegate: Column {
                  id: logItemRow
                  required property string modelData
                  required property int index
                  width: parent.width
                  spacing: Style.spacing.xs

                  readonly property var itemState: root.itemStateFor(logItemRow.index)
                  readonly property color itemColor: root.itemColorFor(logItemRow.index)
                  property bool commentOpen: false

                  Rectangle {
                    width: parent.width
                    height: itemText.implicitHeight + Style.space(16)
                    radius: Style.cornerRadius
                    color: Qt.rgba(logItemRow.itemColor.r, logItemRow.itemColor.g, logItemRow.itemColor.b, 0.08)
                    border.color: Qt.rgba(logItemRow.itemColor.r, logItemRow.itemColor.g, logItemRow.itemColor.b, 0.35)
                    border.width: 1

                    Text {
                      id: itemText
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.top: parent.top
                      anchors.margins: Style.space(10)
                      text: "• " + logItemRow.modelData
                      color: logItemRow.itemColor
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      wrapMode: Text.WordWrap
                      textFormat: Text.PlainText
                    }
                  }

                  Flow {
                    width: parent.width
                    spacing: Style.spacing.controlGap
                    Button {
                      text: logItemRow.itemState.status === "validated" ? "✔ Validé" : "✔ Valider"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: { logItemRow.commentOpen = false; root.logItemStatusChanged(logItemRow.index, logItemRow.itemState.status === "validated" ? "pending" : "validated", "") }
                    }
                    Button {
                      text: logItemRow.itemState.status === "ignored" ? "🚫 Ignoré" : "🚫 Ignorer"
                      bordered: true
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: { logItemRow.commentOpen = false; root.logItemStatusChanged(logItemRow.index, logItemRow.itemState.status === "ignored" ? "pending" : "ignored", "") }
                    }
                    Button {
                      text: logItemRow.itemState.status === "commented" ? "💬 Commenté" : "💬 Commenter"
                      bordered: true
                      foreground: root.foreground
                      accent: logItemRow.itemState.status === "commented" ? root.warningColor : root.accent
                      onClicked: logItemRow.commentOpen = !logItemRow.commentOpen
                    }
                  }

                  Column {
                    visible: logItemRow.commentOpen || logItemRow.itemState.status === "commented"
                    width: parent.width
                    spacing: Style.spacing.xxs
                    TextField {
                      id: itemCommentField
                      width: parent.width
                      text: logItemRow.itemState.comment
                      placeholderText: "Expliquez à l'agent ce qui ne va pas sur ce point…"
                      foreground: root.foreground
                      accent: root.accent
                      maximumLength: 500
                    }
                    Button {
                      text: "Enregistrer ce commentaire"
                      bordered: true
                      enabled: itemCommentField.text.trim() !== ""
                      foreground: root.foreground
                      accent: root.accent
                      onClicked: {
                        root.logItemStatusChanged(logItemRow.index, "commented", itemCommentField.text.trim())
                        logItemRow.commentOpen = false
                      }
                    }
                  }
                }
              }
            }

            // ---- relance de la lecture avec les retours ----
            Column {
              visible: root.hasItemizedLog
              width: parent.width
              spacing: Style.spacing.xs

              Text {
                width: parent.width
                text: "✔ " + root.validatedCount + " validé(s) · 💬 " + root.commentedCount + " commenté(s) · 🚫 " + root.ignoredCount + " ignoré(s) · " + root.pendingCount + " non traité(s)"
                color: Qt.darker(root.foreground, 1.3)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.WordWrap
              }
              Text {
                width: parent.width
                text: "L'agent relit toute la copie : les points validés et commentés lui sont transmis, les ignorés et les non traités ne le sont pas. Les cases de la grille sont réécrites (vos modifications à la main dans « Détails » sont perdues) ; l'appréciation est conservée."
                color: Qt.darker(root.foreground, 1.5)
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }
              Button {
                text: "🔁 Relancer la lecture"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                onClicked: root.relaunchRequested()
              }
            }

            Row {
              spacing: Style.spacing.controlGap

              Button {
                visible: root.status === "done"
                text: root.reviewed ? "✔ Vérifié" : "☐ Marquer comme vérifié"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                onClicked: root.reviewedToggled()
              }
              Button {
                text: "Fermer"
                bordered: true
                foreground: root.foreground
                accent: root.accent
                onClicked: root.canceled()
              }
            }
          }
        }
      }
    }
  }
}
