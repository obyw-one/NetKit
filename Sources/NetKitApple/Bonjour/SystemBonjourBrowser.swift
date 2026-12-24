#if canImport(Darwin)
import CoreKit
import Foundation

// MARK: - SystemBonjourBrowser

/// Production adapter wrapping ``NetServiceBrowser``.
///
/// Schedules the underlying browser on the main ``RunLoop`` so that delegate
/// callbacks fire reliably. The ``SystemBonjourBrowser/browsingDelegate``
/// property must be set before calling ``searchForServices(ofType:inDomain:)``.
///
/// This class conforms to ``BonjourNetworkBrowsing`` and is the default
/// dependency injected by ``MDNSBrowser``.
///
/// ## Why `@unchecked Sendable` stays here
///
/// Spec 610d808a BR-LS-06 admits exactly three reasons, and this type has two of
/// them: `NetServiceBrowserDelegate` is a Foundation protocol that requires
/// `NSObject` inheritance, and `NSObject` is not `Sendable`; and the stored
/// `NetServiceBrowser` is a non-`Sendable` Apple object held for this object's
/// lifetime. No lock can retire either, so the conformance is a NAMED ALLOWANCE
/// in `UncheckedSendableRatchetTests`, not an oversight.
///
/// **The allowance does not cover the state.** `browsingDelegate` was a bare
/// `weak var` written by the caller and read from the RunLoop the delegate
/// callbacks arrive on — the attribute silenced the compiler about a mutation
/// that really did cross domains. It is now one ``LockedState`` and the public
/// surface is unchanged, because an irreducible conformance must not be read as
/// permission to leave the state unguarded.
public final class SystemBonjourBrowser: NSObject, BonjourNetworkBrowsing, NetServiceBrowserDelegate, @unchecked Sendable {

    // MARK: - BonjourNetworkBrowsing

    /// Still `weak`, and deliberately: ``MDNSBrowser`` owns its browser, which
    /// owns this adapter, so a strong delegate would close the cycle.
    public var browsingDelegate: (any BonjourNetworkBrowsingDelegate)? {
        get { delegateBox.withLock { $0.delegate } }
        set { delegateBox.withLock { $0.delegate = newValue } }
    }

    public func searchForServices(ofType type: String, inDomain domain: String) {
        browser.searchForServices(ofType: type, inDomain: domain)
    }

    public func stop() {
        browser.stop()
    }

    // MARK: - Init

    override public init() {
        super.init()
        browser.delegate = self
        // Schedule on the main RunLoop so delegate callbacks fire even when
        // the calling Task has no RunLoop of its own.
        browser.schedule(in: .main, forMode: .common)
    }

    // MARK: - Private

    /// A weak reference is not made atomic by being weak: the race was on the
    /// property, so the property is what the lock covers. The box is a value,
    /// which is what lets ``LockedState`` take a `Sendable` state parameter.
    private struct DelegateBox: Sendable {
        weak var delegate: (any BonjourNetworkBrowsingDelegate)?
    }

    private let delegateBox = LockedState(DelegateBox())

    private let browser = NetServiceBrowser()

    // MARK: - NetServiceBrowserDelegate

    public func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        let descriptor = BonjourServiceDescriptor(
            name: service.name,
            type: service.type,
            domain: service.domain
        )
        browsingDelegate?.bonjourBrowser(didFind: descriptor, moreComing: moreComing)
    }

    public func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didRemove service: NetService,
        moreComing: Bool
    ) {
        let descriptor = BonjourServiceDescriptor(
            name: service.name,
            type: service.type,
            domain: service.domain
        )
        browsingDelegate?.bonjourBrowser(didRemove: descriptor, moreComing: moreComing)
    }

    public func netServiceBrowserDidStopSearch(_ browser: NetServiceBrowser) {
        browsingDelegate?.bonjourBrowserDidStopSearch()
    }

    public func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didNotSearch errorDict: [String: NSNumber]
    ) {
        let code = errorDict[NetService.errorCode]?.intValue ?? -1
        browsingDelegate?.bonjourBrowser(
            didNotSearch: BonjourDiscoveryError.searchFailed("NetServiceBrowser error code: \(code)")
        )
    }
}
#endif
