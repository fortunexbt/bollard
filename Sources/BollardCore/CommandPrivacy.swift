import Foundation

/// Detect explicit credential fields without interpreting or executing the command.
public enum CommandPrivacy {
  private static let fields: Set<String> = [
    "auth", "authorization", "oauth", "bearer", "token", "jwt", "password", "passwd", "pass",
    "passphrase", "secret", "credential", "credentials", "cookie", "cookies", "session",
    "signature", "csrf", "xsrf", "otp", "apikey", "accesskey", "privatekey", "secretkey",
    "accesskeyid", "sessionid", "codeverifier", "clientsecret", "authcode", "sessionkey",
  ]
  private static let suffixes = [
    "token", "secret", "password", "passwd", "passphrase", "apikey", "privatekey", "accesskey",
    "authorization", "credential", "signature", "accesskeyid", "sessionid", "sessionkey",
  ]

  public static func containsSensitiveArguments(_ args: [String]) -> Bool {
    var httpClient = false
    for argument in args {
      if argument == "curl" || argument.hasSuffix("/curl") { httpClient = true }
      if httpClient
        && (argument.hasPrefix("-u") || argument.hasPrefix("-H") || argument.hasPrefix("-b"))
      {
        return true
      }
      var text = argument.lowercased()
      // Nested redirect URLs may encode the parameter names as well as their values.
      for _ in 0...3 {
        if containsField(text) { return true }
        guard text.contains("%"), let decoded = text.removingPercentEncoding, decoded != text else {
          break
        }
        text = decoded.lowercased()
      }
    }
    return false
  }

  private static func containsField(_ text: String) -> Bool {
    if text.contains("@") && text.contains("//") {
      for part in text.components(separatedBy: "//").dropFirst() {
        let authority = part.prefix { !$0.isWhitespace && !"/?#\"'".contains($0) }
        if authority.contains("@") { return true }
      }
    }
    if text.contains("-----begin") && text.contains("private key-----") { return true }
    // A field may be inside shell source, a quoted JSON key, a header, or a URL query.
    for word in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && !"-_.".contains($0) })
    {
      let tail = text[word.endIndex...]
      if word == "bearer"
        && (text == "bearer" || tail.first?.isWhitespace == true || tail.first == "+")
      {
        return true
      }
      let flag = word.first == "-"
      let separator = tail.first { !$0.isWhitespace && $0 != "\"" && $0 != "'" }
      guard flag || separator == "=" || separator == ":" else { continue }
      let parts = word.split { "-_.".contains($0) }
      let key = parts.joined(separator: "")
      if fields.contains(key) || parts.contains(where: { fields.contains(String($0)) })
        || suffixes.contains(where: { key.hasSuffix($0) })
      {
        return true
      }
      if ["key", "sig", "pwd", "sid"].contains(key) || parts.last == "key" { return true }
      if separator == "=", ["code", "state"].contains(key) { return true }
      if flag && ["user", "header", "headers", "httpheader", "proxyuser"].contains(key) {
        return true
      }
    }
    return false
  }

  /// History stores replayable argv. Even benign inline source is too opaque to persist.
  public static func canRemember(_ args: [String]) -> Bool {
    guard let first = args.first, !first.isEmpty, args.count <= 256 else { return false }
    var remaining = 16_384
    var interpreter = ""
    var beforeScript = true
    for arg in args {
      let size = arg.utf8.count
      guard size <= 4096, size <= remaining,
        arg.rangeOfCharacter(from: .newlines.union(.controlCharacters)) == nil
      else { return false }
      remaining -= size
      if arg.first != "-" {
        let name = String(arg.split(separator: "/").last ?? "").lowercased()
        if name == "eval" && interpreter == "deno" { return false }
        if Policy.shells.contains(name) || name.hasPrefix("python") || name.hasPrefix("pypy")
          || [
            "node", "nodejs", "bun", "deno", "tsx", "ts-node", "ruby", "perl", "php",
            "swift", "lua", "rscript", "elixir", "osascript", "pwsh", "powershell",
          ].contains(name)
        {
          interpreter = name
          beforeScript = true
        } else {
          beforeScript = false
        }
        continue
      }
      if arg == "--eval" || arg.hasPrefix("--eval=") { return false }
      if interpreter.isEmpty { continue }
      if Policy.shells.contains(interpreter) || interpreter.hasPrefix("python")
        || interpreter.hasPrefix("pypy")
      {
        if arg == "--command" || arg.hasPrefix("--command=")
          || (!arg.hasPrefix("--") && arg.contains("c"))
        {
          return false
        }
      } else if interpreter == "php" {
        if arg.hasPrefix("-r") || arg == "--run" || arg.hasPrefix("--run=") { return false }
      } else if interpreter == "pwsh" || interpreter == "powershell" {
        if ["-c", "-command", "-enc", "-encodedcommand"].contains(arg.lowercased()) {
          return false
        }
      } else if arg.hasPrefix("-e") || arg.hasPrefix("-E") || arg == "--print"
        || arg.hasPrefix("--print=")
        || (beforeScript && arg.hasPrefix("-p") && ["node", "nodejs", "bun"].contains(interpreter))
      {
        return false
      }
    }
    return !containsSensitiveArguments(args)
  }
}
