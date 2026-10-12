import CoreGraphics
import Foundation

protocol VisualActionAdapting: AnyObject {
    func primaryClick(at point: CGPoint) throws
}

enum VisualActionAdapterError: LocalizedError {
    case eventCreationFailed
    var errorDescription: String? { "The constrained primary-click event could not be created." }
}

/// The only event-generation surface in Hira. It accepts one already-validated point and can
/// emit only a primary mouse down/up pair; no arbitrary event type, keyboard, drag, or scroll API exists.
final class SystemVisualActionAdapter: VisualActionAdapting {
    func primaryClick(at point: CGPoint) throws {
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                                 mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp,
                               mouseCursorPosition: point, mouseButton: .left) else {
            throw VisualActionAdapterError.eventCreationFailed
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
