import Foundation
import AppKit

public protocol HydroAny {}

extension HydroAny {
    @discardableResult
    @inlinable
    public func apply(_ block: (Self) -> Void) -> Self {
        block(self)
        return self
    }

    @discardableResult
    @inlinable
    public func also(_ block: (Self) -> Void) -> Self {
        block(self)
        return self
    }

    @inlinable public func takeIf(_ predicate: (Self) -> Bool) -> Self? { predicate(self) ? self : nil }
    @inlinable public func then<R>(_ body: (Self) -> R) -> R { body(self) }

    var noopKeyPath: () {
        get { () }
        set {} // swiftlint:disable:this unused_setter_value
    }
}

extension Int: HydroAny {}
extension String: HydroAny {}
extension Character: HydroAny {}
extension Regex: HydroAny {}
extension Array: HydroAny {}
extension URL: HydroAny {}
extension CGFloat: HydroAny {}
extension AXUIElement: HydroAny {}
extension CGPoint: HydroAny {}
