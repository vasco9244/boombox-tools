func clean(_ value: String) -> String {
    value.replacingOccurrences(of: "\t", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
}

func trackMessage(_ number: String, _ status: String, _ title: String, _ reason: String = "") -> String {
    "\(number) \(status) \(clean(title))" + (reason.isEmpty ? "" : " (\(clean(reason)))")
}
