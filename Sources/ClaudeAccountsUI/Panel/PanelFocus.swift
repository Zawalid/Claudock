import SwiftUI

/// Sees that a field has really taken the keyboard. One that has only just appeared can drop the request without a
/// word, and typing then goes nowhere, so it is made again until it holds or something else wants the keyboard.
@MainActor
func holdKeyboard(_ focused: FocusState<Bool>.Binding, while wanted: () -> Bool) async {
    focused.wrappedValue = true
    for _ in 0..<5 {
        try? await Task.sleep(for: .milliseconds(30))
        guard !focused.wrappedValue, wanted() else { return }
        focused.wrappedValue = true
    }
}
