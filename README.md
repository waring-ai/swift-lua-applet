# Swift Lua Applet

Embed native SwiftUI applets described by sandboxed Lua 5.4 scripts. Requires Swift 6.2 and macOS 15 or iOS 26 or later.

Add the package in Xcode or SwiftPM:

```swift
.package(url: "https://github.com/waring-ai/swift-lua-applet.git", branch: "main")
```

Link `.product(name: "Applets", package: "swift-lua-applet")` for the renderer and session. The separate `LuaSandbox` product exposes the bounded interpreter without SwiftUI.

```swift
import Applets

let session = AppletSession(script: scriptURL, files: dataDirectory) { lua, context in
    lua.register("title", in: "catalog") { _ in [.string("Observations")] }
}

AppletView(session: session)
```

The configuration closure runs for each fresh interpreter. Pass the same configuration to
`AppletInspection.report` to validate scripts with their host bindings. Registered functions execute
synchronously and are available during load, render, and handlers. Keep them short and grant only
the access intended for the script. The `AppletHostContext` passed with the state tells them which step they run
in: `context.isRendering`, `context.isHandling`, `context.log(_:)` for the applet's log, and
`context.refuseWhileRendering("db.exec")`, which fails a call from `render()` the way the built-in writers do.

```lua
function render()
  return ui.text{ catalog.title() }
end
```

For asynchronous work, pass `capabilities` and an `AppletRunner` to the session. For example,
`AppletRunFunction(module: "analysis", name: "fit", kind: "fit", argument: "dataset", requiresFile: true)`
makes `analysis.fit("sample.csv", { on_done = function(run) print(run.output) end })` available in handlers.
The runner receives the function descriptor, its string argument and a timeout. It implements execution and cancellation.
The session serializes runs and supplies `runs.get(id)`, `runs.last()`, `runs.list()`, `runs.busy()` and `runs.cancel(id)`.

`AppletReference.text` documents the controls, charts, 2D and Metal canvases, persistent state, file functions and execution limits.
Layouts follow the width they are given without the script measuring anything: `ui.grid{ min_column_width = 120 }`
fits as many columns as the width holds, `max_column_width` keeps them from spreading apart, and `ui.flow` wraps
children of different widths onto new lines. Resizing a window re-lays out the applet in SwiftUI without running Lua.
File access is confined to the supplied directory. Call `session.refresh()` after data changes and `await session.reload()` after script changes.

### Drawing with SwiftUI Canvas

Use `ui.canvas2d` for shapes, Bézier paths, text, gradients and transforms. The `draw` callback runs during
each applet render. SwiftUI fits the drawing to the available space and preserves its aspect ratio on resize.

```lua
function render()
  return ui.canvas2d{ "Sunrise", view_width = 320, height = 160,
    draw = function(c, w, h)
      c:rect(0, 0, w, h, {fill = {"#445A90", "#FFBB80"}})
      c:circle(w / 2, h, 60, {fill = "#FFF0B7"})
    end }
end
```

See [Harbour Light](Packages/lua-metal/Gallery/Applets/HarbourLight.lua) in the gallery to move the sun with
a slider. The **2D canvas** chapter in `AppletReference.text` lists all commands and limits.

### Scripts that are not files

A host that keeps scripts elsewhere, such as in a database, gives the text instead of a URL and hands over each new
version with `reload(source:)`:

```swift
let session = AppletSession(source: script, name: "Orders") { lua, context in
    lua.register("exec", in: "db") { arguments in
        try context.refuseWhileRendering("db.exec")
        return try database.execute(arguments)
    }
}
await session.reload(source: editedScript)
```

Such a script reaches files only when the host passes `files:`; without it the script has no `fs` and no `require`.
It never has `State`, which is kept per script file. `AppletInspection.report(source:name:…)` checks one the same way.

### Acting for the person

An agent can use an applet as the person would. `session.outline` describes the interface with each element's id and
value, and `try await session.perform(.tap, on: "save")`, `.set(.string("Ada"))` or `.submit(nil)` act on an
element and wait until the applet has drawn again. A value is checked and shaped as the control would write it, and
anything the person could not do (a hidden or disabled element, an option a picker does not offer) throws an
`AppletActionError` that says why. An element with `confirm` returns `.awaitingConfirmation` and puts the question to
the person; only they can answer it.

### Several views of one session

A session can be drawn by more than one `AppletView`. `session.isOnScreen` is true while any of them is visible, and
timers are held once the last one is gone. A view the person does not see, such as one drawn offscreen for a
screenshot, should not count: make it with `AppletView(session: session, countsAsOnScreen: false)`.

### Theme and manual

Applets draw in the system's colours. Pass a palette of your own with `AppletView(session:).appletTheme(theme)`.

`AppletReference.text` is the whole authoring manual. A host that gives scripts other things than files builds its
own from `AppletReference.chapters`: `AppletReference.text(replacing: [AppletReference.ChapterTitle.files: nil, …],
appending: [databaseChapter])` leaves out or rewrites the chapters about files, modules, runs and the sandbox and
keeps everything about controls, layout and charts.

## Building from a checkout

SwiftPM fetches the pinned Lua submodule when resolving this package as a dependency. For a direct Git checkout, use:

```sh
git clone --recurse-submodules https://github.com/waring-ai/swift-lua-applet.git
cd swift-lua-applet
swift test
```

In an existing checkout, run `git submodule update --init --recursive` after pulling a changed Lua pin.
The CLua target compiles an explicit subset of the upstream sources alongside its Swift bridge.
Lua's license is included in LICENSE-Lua.txt.

## Example gallery

From a checkout, run `swift run AppletGallery` to open the macOS gallery. Select a Lua applet or Metal example in the sidebar. **Live** runs the example and **Source** shows its bundled Lua script. Each example has its own files directory under Application Support/AppletGallery.

[Chart Techniques](Packages/lua-metal/Gallery/Applets/ChartTechniques.lua) demonstrates interval marks, a variable-width histogram, heatmap cells, bubble selection, concentric donuts, function plots, a scrollable date axis, annotated dual-axis data, a brushable parametric orbit and a rotatable height-colored 3D surface. You can hover over a donut segment, pinch the date window to zoom, or brush the 3D station chart to select points. The 3D examples require macOS 26. Click the surface to read its interpolated height. The Functions tab demonstrates a two-bound function band, a signed logarithmic scale, and a series-specific stroke pattern.

Five more applets show the controls and behaviour described in the reference's Layout, Inputs, Text and display, Pointer, motion and scrolling, and Context menus, confirmations and keyboard chapters:

- [Release Train](Packages/lua-metal/Gallery/Applets/ReleaseTrain.lua) nests builds under their release trains in one table. You can sort and hide its columns, pick several rows for the toolbar to act on, right-click rows for the same actions, and double-click a build to open it.
- [Travel Request](Packages/lua-metal/Gallery/Applets/TravelRequest.lua) is a form with date, colour, secure text, search and number inputs.
- [Status Wall](Packages/lua-metal/Gallery/Applets/StatusWall.lua) combines Markdown text, symbol rendering modes and effects, gauges and materials. Its cards sit in an adaptive grid whose column count follows the window width, and its legend is a `ui.flow` that wraps when the toolbar is narrow.
- [Build Tail](Packages/lua-metal/Gallery/Applets/BuildTail.lua) follows a build log with `ui.lines`. It also shows hover, taps, `scroll_to` and transitions.
- [Triage Inbox](Packages/lua-metal/Gallery/Applets/TriageInbox.lua) is a support inbox with context menus, a confirmation before a ticket closes, alerts, keyboard shortcuts and focus.

Select **Metal → Meridian Observatory** to explore a ray-traced clockwork armillary. Drag to orbit, scroll to examine the engraved dial and gears, and press Space to stop the clock for a progressively refined view. Escape releases the canvas. The demo requires a Metal device with ray tracing support. [Gallery source](Packages/lua-metal/Examples/MeridianObservatory.lua)

![Meridian Observatory rendered in Metal, with a brass armillary, enamel globe, and exposed gear train.](Documentation/Images/meridian-observatory.jpg)

**Metal → Caldera Afterglow** follows an erupting volcano at dusk. Watch fire light the ash column from below, follow cooling lava through the basalt field, or trigger a fresh burst of spatter from the crater. Drag to orbit, scroll to zoom, and press Space to freeze the eruption. Escape releases the canvas. The applet ray-marches fire, ash, and steam in Metal compute shaders. [Gallery source](Packages/lua-metal/Examples/CalderaAfterglow.lua)

![Caldera Afterglow rendered in Metal, with a windblown ash column, branching lava channels, and steam rising from the basalt.](Documentation/Images/caldera-afterglow.jpg)

## Native Metal rendering

Applets can upload BGRA pixels, blend into a reusable render target, sample it in a second pass, and display the result with `ui.canvas{ texture = result }`. For live drawing, `ui.canvas{ on_frame = draw }` supplies elapsed seconds and drawable pixel dimensions. Add `interactive = true` to read mouse and keyboard state through `frame.input`. Click the canvas to take control and press Escape to release it. The [two-pass example](Packages/lua-metal/Examples/TwoPass.lua) animates a filtered sprite and presents it with one GPU submission per frame. The [indexed cubes example](Packages/lua-metal/Examples/IndexedCubes.lua) switches between checkerboard and stripe shaders while two intersecting meshes share one depth attachment. The [instanced cubes example](Packages/lua-metal/Examples/InstancedCubes.lua) draws 100 individually colored cubes with one indexed draw. The [lua-metal package guide](Packages/lua-metal/README.md) includes a complete applet and instructions for loading the same module from stock Lua 5.4.
