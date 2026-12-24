import SwiftUI
import Security

// A release build may pin a public GitHub release repository at build time.
// No account or source-repository token is used, and the local beta has no feed.
struct PublishedVersion: Decodable {
    struct Asset: Decodable {
        var name: String
        var browser_download_url: URL
        var size: Int
    }
    let tag_name: String
    let prerelease: Bool
    let draft: Bool
    let assets: [Asset]
    var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }
    static func valid(_ repo:String) -> Bool {
        repo.range(of:"^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}$",options:.regularExpression) != nil
    }
    static func parts(_ version:String) -> [Int]? {
        guard version.range(of:"^[0-9]{1,5}\\.[0-9]{1,5}\\.[0-9]{1,5}$",options:.regularExpression) != nil else { return nil }
        return version.split(separator:".").compactMap { Int($0) }
    }
    func candidate(repo:String, installed:String) throws -> Asset? {
        guard !draft, !prerelease, Self.valid(repo), let local = Self.parts(installed), let remote = Self.parts(version) else { throw URLError(.cannotParseResponse) }
        guard local.lexicographicallyPrecedes(remote) else { return nil }
        let allowed = "KeepWorking-\(version).dmg"
        guard let asset = assets.first(where:{ $0.name == allowed && $0.size > 0 && $0.size <= 200_000_000 }),
              asset.browser_download_url.absoluteString == "https://github.com/\(repo)/releases/download/\(tag_name)/\(allowed)" else {
            throw URLError(.badURL)
        }
        return asset
    }
}

final class Updates: ObservableObject {
    static let repository = (Bundle.main.object(forInfoDictionaryKey:"KWReleaseRepository") as? String) ?? ""
    static var configured: Bool { PublishedVersion.valid(repository) && CoolingBridge.team != nil }
    @Published private(set) var busy = false
    @Published private(set) var message = ""
    @Published private(set) var available: PublishedVersion.Asset?
    @Published var ready: URL?
    private var timer: Timer?
    static let automatic = "KW2.updates.automatic"
    private let client = URLSession(configuration:.ephemeral)
    func schedule() {
        timer?.invalidate()
        guard Self.configured, UserDefaults.standard.bool(forKey:Self.automatic) else { return }
        check()
        timer = Timer.scheduledTimer(withTimeInterval:86400,repeats:true) { [weak self] _ in self?.check() }
    }
    func check() {
        guard !busy, Self.configured, let url = URL(string:"https://api.github.com/repos/\(Self.repository)/releases/latest") else { return }
        busy = true
        message = ""
        available = nil
        let installed = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
        client.dataTask(with:url) { [weak self] data,response,error in
            let result: Result<PublishedVersion.Asset?,Error> = Result {
                guard let data, error == nil, data.count <= 2_000_000, (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                let release = try JSONDecoder().decode(PublishedVersion.self,from:data)
                return try release.candidate(repo:Self.repository,installed:installed)
            }
            DispatchQueue.main.async {
                self?.busy = false
                switch result {
                case .success(let item): self?.available = item; self?.message = item == nil ? "已是最新版本":"发现新版本"
                case .failure: self?.message = "无法检查更新"
                }
            }
        }.resume()
    }
    // Verify the signed disk image before offering to open it. A data file from
    // a matching URL or an unsigned image does not qualify as a trusted update.
    static func accepts(_ url:URL, team:String) -> Bool {
        guard team.range(of:"^[A-Z0-9]{10}$",options:.regularExpression) != nil else { return false }
        let filter = "anchor apple generic and identifier \"local.ari.LidStay.diskimage\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        var req: SecRequirement?, code: SecStaticCode?
        let flags = SecCSFlags(rawValue:0)
        guard SecRequirementCreateWithString(filter as CFString,flags,&req) == errSecSuccess, let req,
              SecStaticCodeCreateWithPath(url as CFURL,flags,&code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code,flags,req) == errSecSuccess
    }
    func fetch() {
        guard !busy, let asset = available, let team = CoolingBridge.team else { return }
        busy = true
        client.downloadTask(with:asset.browser_download_url) { [weak self] tmp,response,error in
            var output: URL?
            do {
                guard let tmp, error == nil, (response as? HTTPURLResponse)?.statusCode == 200,
                      response?.url?.scheme == "https", try tmp.resourceValues(forKeys:[.fileSizeKey]).fileSize == asset.size,
                      Self.accepts(tmp,team:team) else { throw URLError(.cannotDecodeContentData) }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
                let target = dir.appendingPathComponent(asset.name)
                try FileManager.default.moveItem(at:tmp,to:target)
                output = target
            } catch { output = nil }
            let verified = output
            DispatchQueue.main.async {
                self?.busy = false
                if verified == nil { self?.message = "下载或签名验证失败" }
                self?.ready = verified
            }
        }.resume()
    }
}

struct UpdateSection: View {
    @ObservedObject var updates: Updates
    @AppStorage(Updates.automatic) private var automatic = false
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Toggle(tr("自动检查更新"),isOn:$automatic).fixedSize().onChange(of:automatic) { _ in updates.schedule() }
                Spacer()
                if updates.busy { ProgressView().controlSize(.small) }
                Button(tr("检查更新")) { updates.check() }.disabled(updates.busy)
            }.disabled(!Updates.configured)
            if !Updates.configured { Text(tr("本地版未连接发布仓库。")).foregroundColor(.secondary) }
            else {
                Text(tr(updates.message))
                if let asset = updates.available { Button(tr("下载并验证")+" · "+asset.name) { updates.fetch() }.disabled(updates.busy) }
            }
        }.confirmationDialog(tr("签名已验证，打开安装包？"),isPresented:Binding(get:{updates.ready != nil},set:{ if !$0 { updates.ready = nil } }),titleVisibility:.visible,presenting:updates.ready) { url in
            Button(tr("打开安装包")) {
                if let team = CoolingBridge.team, Updates.accepts(url,team:team) { NSWorkspace.shared.open(url) }
            }
        }
    }
}
