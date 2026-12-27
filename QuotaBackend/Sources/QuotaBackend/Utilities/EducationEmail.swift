import Foundation

/// 按域名识别学校邮箱：美国用 `.edu`，其他国家和地区用 `.edu.xx` 或 `.ac.xx`（如 snu.ac.kr、ox.ac.uk）。
enum EducationEmail {
    static func matches(_ email: String?) -> Bool {
        guard let domain = email?.split(separator: "@", omittingEmptySubsequences: false).last?.lowercased(),
              email?.contains("@") == true else { return false }
        let labels = domain.split(separator: ".")
        guard labels.count >= 2, let last = labels.last else { return false }
        if last == "edu" { return true }
        return labels.count >= 3 && last.count == 2 && ["edu", "ac"].contains(labels[labels.count - 2])
    }
}
