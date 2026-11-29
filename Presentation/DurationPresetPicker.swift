import AppKit
import SwiftUI

struct DurationPresetPicker: NSViewRepresentable {
    @ObservedObject var model: SessionModel
    private let presets: [(preset: EndTimeSelection.Preset, title: String)] = [
        (.oneHour, "1 hour"),
        (.threeHours, "3 hours"),
        (.sixHours, "6 hours"),
        (.nineHours, "9 hours"),
        (.indefinitely, "∞")
    ]

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: presets.map { title(for: $0) }, trackingMode: .selectOne,
            target: context.coordinator, action: #selector(Coordinator.selectPreset(_:)))
        control.controlSize = .small
        control.font = AppStyle.Font.controlLabel
        control.segmentStyle = .rounded
        control.segmentDistribution = .fillEqually
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for (index, option) in presets.enumerated() { control.setTag(option.preset.rawValue, forSegment: index) }
        updateNSView(control, context: context)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        control.isEnabled = context.environment.isEnabled
        for (index, option) in presets.enumerated() {
            control.setLabel(title(for: option), forSegment: index)
            if option.preset == .indefinitely {
                control.setToolTip(localized("Until stopped manually"), forSegment: index)
            }
        }
        control.setAccessibilityLabel(localized("Duration"))
        control.selectedSegment = presets.firstIndex { $0.preset == model.selectedEndTimePreset } ?? -1
    }

    private func title(for option: (preset: EndTimeSelection.Preset, title: String)) -> String {
        option.preset == .indefinitely ? option.title : localized(option.title)
    }

    final class Coordinator: NSObject {
        private let model: SessionModel
        init(model: SessionModel) { self.model = model }

        @objc func selectPreset(_ sender: NSSegmentedControl) {
            guard sender.selectedSegment >= 0 else { return }
            let preset = sender.tag(forSegment: sender.selectedSegment)
            AppStyle.commitActiveFieldEditor(in: sender.window)
            model.selectEndTimePreset(preset)
        }
    }
}
