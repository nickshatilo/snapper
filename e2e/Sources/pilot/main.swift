import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
let journeys: [Journey] = [
    .areaCapture,
    .areaCaptureLive,
    .shortcuts,
    .automationLinks,
    .formatHEIC,
    .overlayAutoClose,
    .overlayKeyboard,
    .areaAdjust,
    .areaRepeat,
    .areaCursor,
    .areaCursorLive,
    .codeCopy,
    .setupTryItNow,
    .pinsClickThrough,
    .editorTools,
    .editorOpen,
    .firstLaunch,
    .history,
    .quitKeepsCaptures,
    .quitAsksFirst,
    .update,
    .updateInApp,
    .speedAndLongUse,
    .editAndSave,
    .dragOutSaved,
    .dragOutUnsaved,
    .twentyFiveCaptures,
    .pins,
    .windowCapture,
    .screenCapture,
    .scrollList,
    .scrollSafari,
    .copyText,
    .windowShadow,
]

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "page" where arguments.count >= 2:
    let numbers = arguments[1].split(separator: ",").compactMap { Double($0) }
    Page.run(
        frame: CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]),
        text: Array(arguments.dropFirst(2))
    )
case "below" where arguments.count == 3:
    let numbers = arguments[1].split(separator: ",").compactMap { Double($0) }
    BelowPage.run(
        frame: CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3]),
        file: URL(fileURLWithPath: arguments[2])
    )
case "drop" where arguments.count == 2, "drop-pictures" where arguments.count == 2:
    DropTarget.run(folder: URL(fileURLWithPath: arguments[1]), takesFiles: arguments[0] == "drop")
case "list":
    for journey in journeys { print("\(journey.name)\t\(journey.title)") }
case "run":
    exit(Runner.run(Array(arguments.dropFirst())))
default:
    print("""
    Checks Snapper on a real desktop, with the real mouse and keyboard.

      pilot list
      pilot run [journey…] [--app /Applications/Snapper.app] [--out folder]
    """)
    exit(64)
}
