import SwiftUI
import VersaillesRuntime

/// Keep the system controls' focus and activation behavior under a shared material.
struct SetupButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false
    let prominent: Bool
    init(prominent: Bool = false) { self.prominent = prominent }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(prominent ? Color.white : .primary)
            .padding(.horizontal, 14).frame(minHeight: 32)
            .background { ControlGlass(selected: prominent) }
            .contentShape(Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.74 : 1) : 0.46)
            .scaleEffect(!reduced && configuration.isPressed ? 0.965 : 1)
            .offset(y: hovered && enabled && !reduced && !configuration.isPressed ? -1 : 0)
            .animation(.easeOut(duration: 0.16), value: hovered)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct ControlGlass: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var selected = false
    private let graphite = Color(dobra: 0x142449)

    var body: some View {
        Capsule().fill(selected ? graphite : .primary.opacity(0.055))
            .background {
                if opaque {
                    Capsule().fill(Color(nsColor: .controlBackgroundColor))
                } else if #available(macOS 26, *) {
                    Color.clear.glassEffect(.regular.interactive(), in: .capsule)
                } else {
                    Capsule().fill(.thinMaterial)
                }
            }
            .overlay(Capsule().strokeBorder(.primary.opacity(0.09)))
    }
}

struct SetupSwitch: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 9) {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    ControlGlass(selected: configuration.isOn)
                    Circle().fill(.white).padding(3)
                        .shadow(color: .black.opacity(0.21), radius: 2, y: 1)
                }.frame(width: 38, height: 23)
                configuration.label
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduced ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: configuration.isOn)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

struct SetupFieldStyle: TextFieldStyle {
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain).focused($focused)
            .padding(.horizontal, 13).padding(.vertical, 9)
            .background {
                let shape = RoundedRectangle(cornerRadius: 12)
                if opaque {
                    shape.fill(Color(nsColor: .controlBackgroundColor))
                } else if #available(macOS 26, *) {
                    Color.clear.glassEffect(.regular, in: shape)
                } else {
                    shape.fill(.thinMaterial)
                }
                shape.strokeBorder(focused ? Color.setupAccent : .primary.opacity(0.14), lineWidth: focused ? 2 : 1)
            }
    }
}

struct SetupTabs<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Namespace private var indicator

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.0) { value, title in
                Button {
                    withAnimation(reduced ? .easeInOut(duration: 0.15) : .spring(response: 0.32, dampingFraction: 0.82)) {
                        selection = value
                    }
                } label: {
                    Text(title).font(.system(size: 13, weight: .medium)).padding(.horizontal, 15)
                        .frame(height: 30)
                        .background {
                            if selection == value {
                                ControlGlass().matchedGeometryEffect(id: "selection", in: indicator)
                            }
                        }.contentShape(Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }.padding(4).background(.primary.opacity(0.06), in: Capsule())
    }
}

extension EnvironmentValues {
    @Entry var mareVisible = false
}

/// Indeterminate work never reports a fabricated percentage.
struct MareProgress: View {
    @Environment(\.mareVisible) private var visible
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced || !visible)) { time in
            Circle().trim(from: 0, to: 0.74)
                .stroke(Color.setupAccent.gradient, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(reduced ? 0 : time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
        }
        .frame(width: 18, height: 18).accessibilityLabel(appText("Em andamento", "In progress", chinese: "进行中"))
    }
}

/// How much of something, 0...1, beside words that say it. `mark`: what it has to reach.
struct SetupBar: View {
    let value: Double
    var mark: Double?

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(.primary.opacity(0.12))
                .overlay(alignment: .leading) {
                    Capsule().fill(Color.setupAccent).frame(width: proxy.size.width * Self.part(value))
                }
                .overlay(alignment: .leading) {
                    if let mark {
                        Capsule().fill(.primary.opacity(0.7)).frame(width: 2, height: 13)
                            .offset(x: proxy.size.width * Self.part(mark) - 1)
                    }
                }
        }
        .frame(height: 5).accessibilityHidden(true)
    }

    private static func part(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
}

struct MarePrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .shadow(color: Color.setupAccent.opacity(enabled ? 0.2 : 0), radius: hovered ? 9 : 5, y: 4)
            .brightness(hovered && enabled ? 0.055 : 0)
            .opacity(enabled ? 1 : 0.48)
            .scaleEffect(!reduced && configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}

struct SetupWarning: View {
    let message: String
    var compact = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let amber = Color(dobra: scheme == .dark ? 0xffbd7a : 0x963d00)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            DobraIcon(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(amber).accessibilityHidden(true)
            if compact {
                Text(verbatim: message).lineLimit(1).help(message)
            } else {
                Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .font(compact ? .caption : .callout)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 0 : 8)
        .background(amber.opacity(compact ? 0 : 0.09), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct DobraIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(LinearGradient(colors: [.white, .action], startPoint: .top, endPoint: .bottom))
            .padding(3)
            .background(Color(dobra: 0x060b1c), in: Circle())
            .overlay(Circle().strokeBorder(prism, lineWidth: 0.8))
    }
}

struct DobraLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.foregroundStyle(Color.reflection).padding(4)
                .background(Color(dobra: 0x060b1c), in: Circle())
            configuration.title
        }
    }
}
