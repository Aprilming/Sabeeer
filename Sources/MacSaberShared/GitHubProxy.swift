import Foundation

/// GitHub 加速域名（HubProxy / gh-proxy / 自定义代理）辅助：将 GitHub HTTPS URL 拼上加速前缀。
public enum GitHubProxy {
    public static let acceleratorOrigin = "https://github.91kfc.vip"
    public static let acceleratorHost = "github.91kfc.vip"
    public static let ghProxyOrigin = "https://gh-proxy.com"

    /// 是否为合法的 GitHub HTTPS 域名 URL（拒绝 http、凭据及其他域名）。
    public static func isGitHubURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else {
            return false
        }
        guard let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        guard isGitHubHost(host) else {
            return false
        }
        // 避免把 URL 中的凭据转发给第三方加速服务
        guard url.user == nil, url.password == nil else {
            return false
        }
        return true
    }

    /// 规范化并校验加速代理前缀（支持 `https://` / `http://`，缺省协议时默认补 `https://`）。
    /// 拒绝包含凭据、查询参数、锚点、非法 host 或指向 GitHub 自身域名的输入。
    public static func normalizedProxyBase(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: String
        if trimmed.contains("://") {
            candidate = trimmed
        } else {
            candidate = "https://" + trimmed
        }

        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = components.host?.lowercased(),
              !host.isEmpty,
              !isGitHubHost(host),
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }

        components.scheme = scheme
        components.host = host
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.url
    }

    /// 使用默认内置加速代理为 GitHub HTTPS URL 生成加速地址。
    public static func acceleratedURL(for url: URL) -> URL? {
        acceleratedURL(for: url, proxyOrigin: acceleratorOrigin)
    }

    /// 使用指定加速代理前缀为 GitHub HTTPS URL 生成加速地址；非 GitHub URL 或代理前缀无效时返回 nil。
    public static func acceleratedURL(for url: URL, proxyOrigin: String) -> URL? {
        guard isGitHubURL(url),
              let base = normalizedProxyBase(proxyOrigin),
              let baseHost = base.host?.lowercased() else {
            return nil
        }

        var target = url.absoluteString
        if let fragmentIndex = target.firstIndex(of: "#") {
            target = String(target[..<fragmentIndex])
        }
        let baseString = base.absoluteString.hasSuffix("/")
            ? String(base.absoluteString.dropLast())
            : base.absoluteString
        guard let accelerated = URL(string: baseString + "/" + target),
              accelerated.host?.lowercased() == baseHost else {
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
