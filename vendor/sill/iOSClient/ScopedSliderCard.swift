import SwiftUI
import UIKit

/// The native adjustment of one Mac slider in App Windows (`ScopedSliderModel.Adjustment`): a compact card at the foot
/// of the picture, there only while the adjustment is open, so the picture stays in view and nothing is left over the
/// picture once it closes. A system slider at the Mac's value, one evenly spaced position per allowed value when the
/// slider has them; a drag previews here with the value shown as it moves, and lifting the finger sends that value once
/// (`StreamClient.setScopedSlider`) when the thumb ended somewhere new. A cancelled touch (a system gesture or the app
/// leaving the front took it), a lift where the touch began, or a release that sent nothing returns to the adjustment's
/// latest value, including a result that came while the finger was down, and sends nothing. What the Mac reads back
/// replaces the preview. A set the connection would not take says so and can be released again. A refusal or a result
/// the Mac could not read back leaves the slider inactive with a note, and a value it did not read back is never shown
/// as its value. That retired control is disabled in SwiftUI and stays disabled in UIKit; a later touch or VoiceOver
/// step does not preview another number or send. Closing sends nothing and stays available.
struct ScopedSliderCard: View {
    let adjustment: ScopedSliderModel.Adjustment
    /// Sends a released value; true when it went out.
    let set: (Double) -> Bool
    let close: () -> Void

    @State private var preview: Double
    @State private var dragging = false

    init(adjustment: ScopedSliderModel.Adjustment, set: @escaping (Double) -> Bool, close: @escaping () -> Void) {
        self.adjustment = adjustment
        self.set = set
        self.close = close
        _preview = State(initialValue: adjustment.shown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let label = adjustment.label {
                        Text(label)
                            .font(.subheadline)
                            .foregroundStyle(Palette.muted.opacity(0.75))
                            .lineLimit(1)
                    }
                    Text(adjustment.confirmed ? adjustment.readout(preview) : "—")
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText(value: preview))
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            HStack(spacing: 10) {
                Text(adjustment.readout(adjustment.minimum))
                    .accessibilityHidden(true)
                MacSlider(adjustment: adjustment, preview: $preview, dragging: $dragging, commit: set)
                    .disabled(adjustment.retired)
                    .frame(height: 44)
                Text(adjustment.readout(adjustment.maximum))
                    .accessibilityHidden(true)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Palette.muted.opacity(0.75))
            .padding(.trailing, 10)
            Text(note ?? " ")
                .font(.footnote)
                .foregroundStyle(Palette.muted.opacity(0.75))
                .opacity(note == nil ? 0 : 1)
                .accessibilityHidden(note == nil)
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.vertical, 8)
        .frame(maxWidth: 480)
        .background(Palette.bar, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.controlOpen, lineWidth: 1))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
        .onChange(of: adjustment) { _, now in
            // Retirement ends a drag here, after the view update. A live drag otherwise keeps its preview
            // until the touch ends. This stays synchronous so a later adjustment is not overtaken.
            if now.retired { dragging = false }
            if !dragging { preview = now.shown }
        }
    }

    private var note: String? { adjustment.note }
}

/// The system slider itself (UISlider), so a lifted touch (`.touchUpInside`, `.touchUpOutside`) and a cancelled one
/// (`.touchCancel`) stay apart, which SwiftUI's Slider reports alike as the end of editing. One finger at a time.
private struct MacSlider: UIViewRepresentable {
    let adjustment: ScopedSliderModel.Adjustment
    @Binding var preview: Double
    @Binding var dragging: Bool
    /// True when the value went out.
    let commit: (Double) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> AdjustableSlider {
        let slider = AdjustableSlider()
        slider.isExclusiveTouch = true
        slider.isContinuous = true
        slider.minimumTrackTintColor = UIColor(Palette.accent)
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let coordinator = context.coordinator
        slider.addTarget(coordinator, action: #selector(Coordinator.touchDown(_:)), for: .touchDown)
        slider.addTarget(coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        slider.addTarget(coordinator, action: #selector(Coordinator.lifted(_:)), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(coordinator, action: #selector(Coordinator.cancelled(_:)), for: .touchCancel)
        slider.step = { [weak coordinator, weak slider] up in
            guard let coordinator, let slider else { return }
            coordinator.step(up: up, slider: slider)
        }
        update(slider, coordinator: coordinator)
        return slider
    }

    func updateUIView(_ slider: AdjustableSlider, context: Context) {
        context.coordinator.parent = self
        update(slider, coordinator: context.coordinator)
    }

    private func update(_ slider: AdjustableSlider, coordinator: Coordinator) {
        let positions = adjustment.positions
        slider.minimumValue = Float(positions.lowerBound)
        slider.maximumValue = Float(positions.upperBound)
        // Drop only the UIKit touch. Preview and dragging are the card's state and change in its onChange.
        if adjustment.retired { coordinator.drag = nil }
        if coordinator.drag == nil {
            let thumb = adjustment.retired ? adjustment.shown : preview
            coordinator.rendering = true
            slider.value = Float(adjustment.position(of: thumb))
            coordinator.rendering = false
        }
        slider.keepsDisabled = adjustment.retired
        slider.isEnabled = !adjustment.retired
        slider.accessibilityLabel = adjustment.label ?? "Mac slider"
        let spoken = adjustment.retired ? adjustment.shown : preview
        slider.accessibilityValue = adjustment.confirmed ? adjustment.readout(spoken) : "Not confirmed"
    }

    final class Coordinator: NSObject {
        var parent: MacSlider
        /// The touch in progress, from touch-down to lift or cancellation.
        var drag: ScopedSliderModel.Drag?
        /// True while `update` is assigning the thumb, so UISlider's value-changed callback does not write SwiftUI state.
        var rendering = false

        init(_ parent: MacSlider) { self.parent = parent }

        @objc func touchDown(_ slider: UISlider) {
            guard !parent.adjustment.retired else {
                holdRetired(slider)
                return
            }
            drag = ScopedSliderModel.Drag(position: Double(slider.value), value: parent.preview)
            parent.dragging = true
        }

        @objc func valueChanged(_ slider: UISlider) {
            guard !parent.adjustment.retired else {
                drag = nil
                guard !rendering else { return }
                holdRetired(slider)
                return
            }
            guard var drag else {
                if rendering { return }
                // No touch of ours is in progress, yet the control moved: UISlider's own gesture settling after the
                // touch ended. On iOS 27 a cancelled touch is followed by changes that put the thumb back where the
                // gesture left it, after `end` already showed the adjustment's latest value. Nothing is sent for them,
                // and the thumb stays on the value shown.
                slider.value = Float(parent.adjustment.position(of: parent.preview))
                return
            }
            if rendering { return }
            drag.moved(to: Double(slider.value), on: parent.adjustment)
            self.drag = drag
            parent.preview = drag.value
            slider.accessibilityValue = parent.adjustment.readout(drag.value)
        }

        @objc func lifted(_ slider: UISlider) { end(lifted: true, slider: slider) }

        @objc func cancelled(_ slider: UISlider) { end(lifted: false, slider: slider) }

        /// The touch ended: what it sent, or else the adjustment's latest value (`Drag.ended`).
        private func end(lifted: Bool, slider: UISlider) {
            guard let drag else { return }
            self.drag = nil
            parent.dragging = false
            if parent.adjustment.retired {
                holdRetired(slider)
                return
            }
            show(drag.ended(lifted: lifted, on: parent.adjustment, send: parent.commit), on: slider)
        }

        /// VoiceOver's increment or decrement: one step, sent at once; a step that did not go out shows the
        /// adjustment's latest value again.
        func step(up: Bool, slider: UISlider) {
            guard !parent.adjustment.retired else {
                holdRetired(slider)
                return
            }
            guard drag == nil else { return }
            let adjustment = parent.adjustment
            let next = adjustment.stepped(from: parent.preview, up: up)
            guard next != parent.preview else { return }
            show(next, on: slider)
            if !parent.commit(next) { show(adjustment.shown, on: slider) }
        }

        private func show(_ value: Double, on slider: UISlider) {
            let adjustment = parent.adjustment
            parent.preview = value
            slider.value = Float(adjustment.position(of: value))
            slider.accessibilityValue = adjustment.confirmed ? adjustment.readout(value) : "Not confirmed"
        }

        /// A retired control keeps the unconfirmed presentation. A stale drag or accessibility callback does not
        /// display a guessed number or send another edit.
        private func holdRetired(_ slider: UISlider) {
            drag = nil
            parent.dragging = false
            let adjustment = parent.adjustment
            parent.preview = adjustment.shown
            (slider as? AdjustableSlider)?.keepsDisabled = true
            slider.isEnabled = false
            slider.value = Float(adjustment.position(of: adjustment.shown))
            slider.accessibilityValue = adjustment.confirmed ? adjustment.readout(adjustment.shown) : "Not confirmed"
        }
    }
}

/// A UISlider whose VoiceOver adjustments go through the Mac slider's own steps instead of a tenth of the range.
private final class AdjustableSlider: UISlider {
    var step: ((Bool) -> Void)?
    /// While the Mac has retired the target, a later enablement write from the hosting hierarchy stays off.
    var keepsDisabled = false

    override var isEnabled: Bool {
        get { super.isEnabled }
        set { super.isEnabled = keepsDisabled ? false : newValue }
    }

    override func accessibilityIncrement() { step?(true) }
    override func accessibilityDecrement() { step?(false) }
}
