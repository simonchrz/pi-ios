import ActivityKit
import PiKit
import SwiftUI
import WidgetKit

/// Die Live Activity einer Session: Sperrbildschirm/Banner und Dynamic
/// Island. Inhalt (Status, Detail) kommt per Push vom Gateway — das Relay
/// stößt ihn aus ActivityUpdate an; die View zeichnet nur, die
/// Zuordnung Status → Wort und Symbol sitzt testbar in PiKit.
struct PiActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PiActivityAttributes.self) { context in
            PiActivityBanner(attributes: context.attributes, state: context.state)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PiActivityGlyph(state: context.state)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if !context.state.detail.isEmpty {
                        Text(context.state.detail)
                            .font(.caption)
                            .lineLimit(2)
                    }
                }
            } compactLeading: {
                PiActivityGlyph(state: context.state)
            } compactTrailing: {
                Text(context.state.compactLabel)
                    .font(.caption2)
                    .foregroundStyle(.tint)
                    .lineLimit(1)
            } minimal: {
                PiActivityGlyph(state: context.state)
            }
        }
    }
}

/// Das Status-Symbol, in der Akzentfarbe wie der Rest der Activity.
struct PiActivityGlyph: View {
    let state: PiActivityContentState
    var body: some View {
        Image(systemName: state.symbol)
            .foregroundStyle(.tint)
    }
}

/// Der Inhalt auf dem Sperrbildschirm bzw. im Banner.
struct PiActivityBanner: View {
    let attributes: PiActivityAttributes
    let state: PiActivityContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: state.symbol)
                Text(state.label).fontWeight(.semibold)
                Spacer(minLength: 0)
            }
            Text(attributes.title)
                .font(.caption)
                .foregroundStyle(.secondary)
            if !state.detail.isEmpty {
                Text(state.detail)
                    .font(.caption)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}