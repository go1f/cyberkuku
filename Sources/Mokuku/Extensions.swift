import AppKit
import SwiftUI

struct CompanionArtwork: Identifiable {
    let id: String
    let title: String
    var draw: ((CGRect) -> Void)? = nil

    static let cat = CompanionArtwork(id: "cat", title: "小灰猫")
}

/// A presentation borrows the existing companion; appearance and interaction stay in the host.
@MainActor
protocol CompanionStage: AnyObject {
    var onReminderChanged: ([String]) -> Void { get set }
    var onHUDInterrupted: () -> Void { get set }
    var contextMenuProvider: (() -> [NSMenuItem])? { get set }
    var visibleReminderMessages: [String] { get }
    func setHUDBubbleSuppressed(_ value: Bool)
    @discardableResult
    func followHUD(center: CGPoint?, left: Bool, emphasis: Bool, scale: CGFloat) -> Bool
    func hopHUD(returning: Bool)
}

extension DesktopPetController: CompanionStage {}

@MainActor
struct ExtensionContext {
    let companion: CompanionStage?
    let bubbles: BubbleOutput
    let openSettings: () -> Void
    let restoringAtLaunch: Bool
    let presence: CompanionPresenceHub

    init(
        companion: CompanionStage?,
        bubbles: BubbleOutput,
        openSettings: @escaping () -> Void,
        restoringAtLaunch: Bool,
        presence: CompanionPresenceHub? = nil
    ) {
        self.companion = companion
        self.bubbles = bubbles
        self.openSettings = openSettings
        self.restoringAtLaunch = restoringAtLaunch
        self.presence = presence ?? CompanionPresenceHub()
    }
}

@MainActor
struct ActiveExtension {
    var configuration: (() -> AnyView)? = nil
    var makeMenu: (() -> NSMenu)? = nil
    var openWindow: (() -> Void)? = nil
    var allowsCompanionShortcut: () -> Bool = { false }
    var artwork: CompanionArtwork? = nil
    var stop: () -> Void = {}
}

@MainActor
struct ExtensionRegistration: Identifiable {
    let id: String
    let title: String
    let detail: String
    let symbol: String
    let builtIn: Bool
    let activate: (ExtensionContext) -> ActiveExtension

    init(
        id: String,
        title: String,
        detail: String,
        symbol: String,
        builtIn: Bool = false,
        activate: @escaping (ExtensionContext) -> ActiveExtension
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.builtIn = builtIn
        self.activate = activate
    }
}

struct ExtensionCatalog: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let id: String
        let apiVersion: Int
    }
    let schema: Int
    let extensions: [Entry]

    static func decode(_ data: Data) throws -> Self {
        let catalog = try JSONDecoder().decode(Self.self, from: data)
        guard catalog.schema == 1, catalog.extensions.count <= 200,
              Set(catalog.extensions.map(\.id)).count == catalog.extensions.count else { throw CatalogError.invalid }
        return catalog
    }

    static func fetch() async throws -> Self {
        let url = URL(string: "https://github.com/go1f/mokuku/releases/latest/download/extensions.json")!
        let (bytes, response) = try await URLSession.shared.bytes(for: URLRequest(url: url, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw CatalogError.unavailable }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 128 * 1024 else { throw CatalogError.invalid }
            data.append(byte)
        }
        return try decode(data)
    }

    enum CatalogError: Error { case unavailable, invalid }
}

@MainActor
final class ExtensionManager: ObservableObject {
    static let preferenceKey = "extensions.installed"

    private let registrations: [ExtensionRegistration]
    private let defaults: UserDefaults
    private let bubbles: BubbleHub
    let presence: CompanionPresenceHub
    private var catalogTask: Task<Void, Never>?
    private let fetchCatalog: @Sendable () async throws -> ExtensionCatalog
    weak var companion: CompanionStage?
    var onChange: (String?, Bool) -> Void = { _, _ in }
    var openSettings: (String) -> Void = { _ in }
    @Published private(set) var installed: [String: Bool]
    @Published private(set) var active: [String: ActiveExtension] = [:]
    @Published private(set) var catalog: [ExtensionRegistration] = []
    @Published private(set) var catalogStatus: CatalogStatus = .idle

    enum CatalogStatus { case idle, loading, loaded, failed }

    init(registrations: [ExtensionRegistration], defaults: UserDefaults, bubbles: BubbleHub,
         presence: CompanionPresenceHub? = nil,
         fetchCatalog: @escaping @Sendable () async throws -> ExtensionCatalog = { try await ExtensionCatalog.fetch() }) {
        self.registrations = registrations
        self.defaults = defaults
        self.bubbles = bubbles
        self.presence = presence ?? CompanionPresenceHub(defaults: defaults)
        self.fetchCatalog = fetchCatalog
        installed = defaults.dictionary(forKey: Self.preferenceKey) as? [String: Bool] ?? [:]
    }

    var installedEntries: [ExtensionRegistration] { registrations.filter { installed[$0.id] != nil } }
    var enabledEntries: [ExtensionRegistration] { installedEntries.filter { active[$0.id] != nil } }
    var builtInEntries: [ExtensionRegistration] { registrations.filter(\.builtIn) }
    var availableBuiltInEntries: [ExtensionRegistration] { builtInEntries.filter { installed[$0.id] == nil } }
    var remoteCatalogEntries: [ExtensionRegistration] { catalog.filter { !$0.builtIn } }

    func restore() {
        for entry in installedEntries where installed[entry.id] == true {
            start(entry, restoringAtLaunch: true)
        }
        onChange(nil, false)
    }

    @discardableResult
    func requestCatalog(onlyIfIdle: Bool = false) -> Task<Void, Never>? {
        if let catalogTask { return catalogTask }
        guard !onlyIfIdle || catalogStatus == .idle else { return nil }
        let fetch = fetchCatalog
        let task = Task(priority: .utility) { [weak self] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            self?.catalogStatus = .loading
            do {
                let result = try await fetch()
                guard !Task.isCancelled, let self else { return }
                let supported = Set(result.extensions.filter { $0.apiVersion == 1 }.map(\.id))
                catalog = registrations.filter { supported.contains($0.id) }
                catalogStatus = .loaded
            } catch {
                if !Task.isCancelled { self?.catalogStatus = .failed }
            }
            self?.catalogTask = nil
        }
        catalogTask = task
        return task
    }

    func install(_ id: String) {
        guard installed[id] == nil,
              (registrations.contains(where: { $0.id == id && $0.builtIn }) ||
               catalog.contains(where: { $0.id == id })) else { return }
        installed[id] = false
        persist()
    }

    func installAndEnable(_ id: String) {
        if installed[id] == nil {
            install(id)
        }
        guard installed[id] != nil else { return }
        setEnabled(true, for: id)
    }

    func setEnabled(_ enabled: Bool, for id: String) {
        guard let previous = installed[id], previous != enabled,
              let entry = registrations.first(where: { $0.id == id }) else { return }
        installed[id] = enabled
        if enabled { start(entry, restoringAtLaunch: false) } else { active.removeValue(forKey: id)?.stop() }
        persist()
        onChange(id, enabled)
    }

    private func start(_ entry: ExtensionRegistration, restoringAtLaunch: Bool) {
        let output = bubbles.open(entry.id)
        var extensionInstance = entry.activate(ExtensionContext(
            companion: companion, bubbles: output, openSettings: { [weak self] in self?.openSettings(entry.id) },
            restoringAtLaunch: restoringAtLaunch, presence: presence))
        let stop = extensionInstance.stop
        extensionInstance.stop = { output.close(); stop() }
        active[entry.id] = extensionInstance
    }

    func shutdown() {
        catalogTask?.cancel()
        catalogTask = nil
        let running = active.values
        active = [:]
        for instance in running { instance.stop() }
    }

    private func persist() { defaults.set(installed, forKey: Self.preferenceKey) }
}
