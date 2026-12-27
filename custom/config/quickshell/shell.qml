// Fluorite default Quickshell shell for the Umbriel Wayland session.
// Seeded into ~/.config/quickshell/shell.qml for new workstation users.
import QtQuick
import Quickshell
import Quickshell.Wayland

ShellRoot {
  Panel {
    id: bar
    anchors.top: parent.top
    anchors.left: parent.left
    anchors.right: parent.right
    height: 32
    color: "#d614141b"

    Text {
      id: clock
      anchors.left: parent.left
      anchors.leftMargin: 12
      anchors.verticalCenter: parent.verticalCenter
      color: "#e6e6e6"
      font.family: "Noto Sans"
      font.pixelSize: 13
      text: Qt.formatDateTime(new Date(), "HH:mm")
    }

    Text {
      anchors.right: parent.right
      anchors.rightMargin: 12
      anchors.verticalCenter: parent.verticalCenter
      color: "#e6e6e6"
      font.family: "Noto Sans"
      font.pixelSize: 13
      text: "Fluorite"
    }

    Timer {
      interval: 30000
      repeat: true
      running: true
      onTriggered: clock.text = Qt.formatDateTime(new Date(), "HH:mm")
    }
  }
}
