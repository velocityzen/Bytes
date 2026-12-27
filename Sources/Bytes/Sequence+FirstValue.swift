extension Sequence {
    /// Returns the first value that a closure finds in the elements of the sequence.
    ///
    /// The search stops at the first value or the first failure. It does not read the elements
    /// after that. This example finds the first chunk that contains text:
    ///
    /// ```swift
    /// let text = chunks.firstValue { chunk in
    ///     chunk.content.readAll().map { bytes in bytes.text(encoding: .utf8) }
    /// }
    /// ```
    ///
    /// - Parameter read: A closure that reads one element. It returns `nil` if the element does not
    ///   have the value.
    /// - Returns: The first value, `nil` if no element has one, or the first failure.
    @inlinable
    public func firstValue<Value, Failure: Error>(
        _ read: (_ element: Element) -> Result<Value?, Failure>
    ) -> Result<Value?, Failure> {
        for element in self {
            switch read(element) {
                case .success(nil): continue
                case let result: return result
            }
        }
        return .success(nil)
    }
}
