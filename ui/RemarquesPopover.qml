import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Ui

// Remarques de l'enseignant sur UNE copie, dictées ou tapées (Gabriel,
// 2026-12-15). Voxtype écrit dans le champ actif : il n'y a donc rien à
// piloter ici, seulement un champ qui prend le focus à l'ouverture. La grille
// de l'agent n'est volontairement PAS montrée : Gabriel doit pouvoir noter
// son avis sans être influencé.
Item {
  id: root

  property bool opened: false
  property string classId: ""
  property string studentId: ""
  property string studentLabel: ""
  property bool corrected: false // la grille de l'agent existe
  property bool busy: false // correction ou confrontation en cours / en file
  property var confrontation: ({ done: false, error: "" })
  property string copyPath: ""
  property real zoom: 1.0
  property color foreground: Color.foreground
  property color background: Color.background
  property color accent: Color.accent
  property string fontFamily: Style.font.family

  signal saved(string classId, string studentId, string text)
  signal confrontRequested(string classId, string studentId)
  signal copyOpenRequested()

  // Ouverture impérative (et non par binding) : le texte, l'élève et l'état
  // ouvert changent ensemble, sans dépendre de l'ordre des bindings.
  function open(classId, studentId, label, text) {
    root.flush()
    saveTimer.stop()
    root.classId = classId
    root.studentId = ""
    field.text = text
    root.studentId = studentId
    root.studentLabel = label
    root.opened = true
    field.cursorPosition = field.length
    field.forceActiveFocus()
  }

  function flush() {
    saveTimer.stop()
    if (root.opened && root.studentId !== "") root.saved(root.classId, root.studentId, field.text)
  }

  function close() {
    root.flush()
    field.focus = false
    root.opened = false
    root.studentId = ""
  }

  visible: opened

  Timer { id: saveTimer; interval: 1500; onTriggered: root.flush() }

  Rectangle {
    anchors.fill: parent
    color: Util.alpha(root.background, 0.7)

    MouseArea { anchors.fill: parent; onClicked: root.close() }

    BorderSurface {
      id: card
      width: Math.min(parent.width - Style.space(40), Style.space(760))
      height: Math.min(parent.height - Style.space(40), Style.space(620))
      anchors.centerIn: parent
      color: root.background
      borderSpec: Border.flat(root.accent, Style.normalBorderWidth)
      padding: Style.space(18)
      radius: Style.cornerRadius

      MouseArea { anchors.fill: parent; onClicked: {} }

      Item {
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset

        Column {
          id: header
          anchors.top: parent.top
          width: parent.width
          spacing: Style.spacing.sm

          Text {
            width: parent.width
            text: "Remarques — " + root.studentLabel
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
          }
          Text {
            width: parent.width
            text: "Dictez (le curseur est déjà dans le champ) ou tapez, puis corrigez la transcription si besoin. Ce texte est envoyé à l'agent : n'y nommez pas l'élève."
            color: Qt.darker(root.foreground, 1.4)
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }
        }

        Rectangle {
          anchors.top: header.bottom
          anchors.topMargin: Style.spacing.lg
          anchors.bottom: footer.top
          anchors.bottomMargin: Style.spacing.lg
          width: parent.width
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
              id: field
              wrapMode: TextArea.Wrap
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Math.round(Style.font.body * root.zoom)
              background: null
              placeholderText: "Ex. : « Paraphrase dans les deux premières analyses. Bonne problématique. Aucune citation dans l'axe II. »"
              onTextChanged: if (root.opened) saveTimer.restart()
              Keys.onEscapePressed: root.close()
            }
          }
        }

        Column {
          id: footer
          anchors.bottom: parent.bottom
          width: parent.width
          spacing: Style.spacing.sm

          Text {
            width: parent.width
            text: root.busy ? "Une correction ou une confrontation est en cours ou en attente pour cette copie. Vos remarques sont enregistrées."
              : root.confrontation.error !== "" ? ("La dernière confrontation n'a pas abouti : " + root.confrontation.error)
              : !root.corrected ? "Copie pas encore corrigée par l'agent : vos remarques sont enregistrées, vous pourrez les confronter ensuite."
              : root.confrontation.done ? "Remarques déjà confrontées. Vous pouvez les compléter et recommencer : les propositions en attente seront remplacées."
              : "L'agent relira la copie et proposera des changements dans « Détails ». Aucune case ne change sans votre accord."
            color: (!root.busy && root.confrontation.error !== "") ? Color.urgent : Qt.darker(root.foreground, 1.4)
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
          }

          Flow {
            width: parent.width
            spacing: Style.spacing.controlGap

            Button {
              text: root.confrontation.done ? "⚖ Confronter à nouveau" : "⚖ Confronter à la grille"
              bordered: true
              enabled: root.corrected && !root.busy && field.text.trim() !== ""
              foreground: root.foreground
              accent: root.accent
              onClicked: {
                var c = root.classId
                var s = root.studentId
                root.close()
                root.confrontRequested(c, s)
              }
            }
            Button {
              text: "👁 Voir la copie"
              bordered: true
              enabled: root.copyPath !== ""
              foreground: root.foreground
              accent: root.accent
              onClicked: root.copyOpenRequested()
            }
            Button {
              text: "Enregistrer et fermer"
              bordered: true
              foreground: root.foreground
              accent: root.accent
              onClicked: root.close()
            }
          }
        }
      }
    }
  }
}
