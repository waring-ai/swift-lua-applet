import SwiftUI

struct AppletCanvas2DView: View {
    let drawing: AppletCanvas2D
    @Environment(\.appletTheme) private var theme

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / drawing.size.width, size.height / drawing.size.height)
            guard scale.isFinite, scale > 0 else { return }
            context.translateBy(
                x: (size.width - drawing.size.width * scale) / 2,
                y: (size.height - drawing.size.height * scale) / 2
            )
            context.scaleBy(x: scale, y: scale)
            context.clip(to: Path(CGRect(origin: .zero, size: drawing.size)))
            for mark in drawing.marks {
                draw(mark, in: context)
            }
        }
        .accessibilityElement(children: .ignore)
    }

    // MARK: - Drawing

    private func draw(_ mark: AppletCanvas2D.Mark, in base: GraphicsContext) {
        var context = base
        context.concatenate(mark.transform)
        context.opacity = mark.opacity
        switch mark.content {
        case .shape(let shape):
            if let fill = AppletFill(shape.fill, direction: shape.direction, theme: theme) {
                context.fill(shape.path, with: .style(fill.style))
            }
            if let stroke = theme.appletColor(shape.stroke) {
                context.stroke(shape.path, with: .color(stroke), lineWidth: shape.lineWidth)
            }
        case .text(let string, let point, let size, let anchor, let color):
            let text = Text(verbatim: string)
                .font(.system(size: size))
                .foregroundStyle(theme.appletColor(color) ?? theme.ink)
            let alignment: UnitPoint = anchor == "leading" ? .leading : anchor == "trailing" ? .trailing : .center
            context.draw(text, at: point, anchor: alignment)
        }
    }
}

// MARK: - Previews

#Preview {
    AppletView(session: AppletSession(source: """
        function render()
          return ui.canvas2d{ "Sunrise", view_width = 320, height = 160,
            draw = function(c, w, h)
              c:rect(0, 0, w, h, {fill = {"#445A90", "#FFBB80"}})
              c:circle(w / 2, h, 60, {fill = "#FFF0B7"})
            end }
        end
        """, name: "Sunrise"))
}
