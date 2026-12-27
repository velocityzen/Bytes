extension Result {
    /// Passes the value that was found to a step that can also find nothing.
    ///
    /// Use this after a search, because a search succeeds with `nil` if it finds nothing. The next
    /// step then does not run, and the result is also `nil`. A failure stays the same.
    ///
    /// ```swift
    /// let header = file
    ///     .chunk(named: "moov", layout: .iso)
    ///     .flatMapFound { movie in movie.chunk(named: "mvhd", layout: .iso) }
    /// ```
    ///
    /// If the next step always gives a value, use ``mapFound(_:)``.
    ///
    /// - Parameter next: A closure that gets the value, and returns another optional value or a
    ///   failure.
    /// - Returns: The result of the next step, `nil` if there is no value, or the failure.
    @inlinable
    public func flatMapFound<Found, Next>(
        _ next: (_ value: Found) -> Result<Next?, Failure>
    ) -> Result<Next?, Failure> where Success == Found? {
        flatMap { found in found.map(next) ?? .success(nil) }
    }

    /// Passes the value that was found to a step that always gives a value.
    ///
    /// Use this after a search, because a search succeeds with `nil` if it finds nothing. The next
    /// step then does not run, and the result is also `nil`. A failure stays the same.
    ///
    /// ```swift
    /// let width = file
    ///     .chunk(named: "IHDR", layout: .png, from: 8)
    ///     .mapFound { header in header.integer(UInt32.self, at: 0, order: .bigEndian) }
    /// ```
    ///
    /// If the next step can also find nothing, use ``flatMapFound(_:)``.
    ///
    /// - Parameter next: A closure that gets the value, and returns another value or a failure.
    /// - Returns: The result of the next step, `nil` if there is no value, or the failure.
    @inlinable
    public func mapFound<Found, Next>(
        _ next: (_ value: Found) -> Result<Next, Failure>
    ) -> Result<Next?, Failure> where Success == Found? {
        flatMapFound { next($0).map(Optional.some) }
    }
}
