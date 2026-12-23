import Foundation

/// GitHub 加速域名（HubProxy）辅助：仅在直连失败时把 GitHub HTTPS URL 拼上加速前缀。
public enum GitHubProxy {
    public static let acceleratorOrigin = "https://github.91kfc.vip"
    public static let acceleratorHost = "github.91kfc.vip"

    /// 是否为合法的 GitHub HTTPS 域名 URL（拒绝 http、凭据、加速域名及其他域名）。
    public static func isGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else {
            return false
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        guard host != acceleratorHost, isGitHubHost(host) else {
            return false
        }
        // 避免把 URL 中的凭据转发给第三方加速服务
        guard url.user == nil, url.password == nil else {
            return false
        }
        return true
    }

    /// 为 GitHub HTTPS URL 生成 HubProxy URL；非 GitHub URL、已有 GitHub 凭据或已是加速地址时返回 nil。
    public static func acceleratedURL(for url: URL) -> URL? {
        guard isGitHubURL(url) else {
            return nil
        }

        var target = url.absoluteString
        if let fragmentIndex = target.firstIndex(of: "#") {
            target = String(target[..<fragmentIndex])
        }
        guard let accelerated = URL(string: acceleratorOrigin + "/" + target),
              accelerated.host?.lowercased() == acceleratorHost else {
            return nil
        }
        return accelerated
    }

    private static func isGitHubHost(_ host: String) -> Bool {
        host == "github.com"
            || host == "githubusercontent.com"
            || host.hasSuffix(".github.com")
            || host.hasSuffix(".githubusercontent.com")
    }
}
