/// Collects values in an array, where each value tells you where to find the next one.
///
/// In many formats, each entry of a list starts with its own length. You know where an entry starts
/// only after you read the one before it. This example reads a list of names, in which one byte
/// before each name contains its length:
///
/// ```swift
/// let names = unfold(from: 0) { offset -> Result<(value: [UInt8], next: Int)?, ByteReaderError> in
///     guard offset < section.size else {
///         return .success(nil)
///     }
///     return section.integer(UInt8.self, at: offset, order: .bigEndian).flatMap { length in
///         section.read(at: offset + 1, count: Int(length)).map { name in
///             (value: name, next: offset + 1 + name.count)
///         }
///     }
/// }
/// ```
///
/// A damaged list can lead back to its own start and never end. If each step reads from a
/// ``ByteReader``, the read limit stops it with ``ByteReaderError/readLimitExceeded``.
///
/// - Parameters:
///   - start: The state for the first step, such as the offset of the first value.
///   - isLast: A closure that returns `true` for the last value to collect. The result includes
///     that value. By default the function collects all values.
///   - next: A closure that gets the current state, and returns the value there and the state for
///     the next step. It returns `nil` if there are no more values.
/// - Returns: The values in order, or the first failure.
@inlinable
public func unfold<State, Value, Failure: Error>(
    from start: State, until isLast: (_ value: Value) -> Bool = { _ in false },
    _ next: (_ state: State) -> Result<(value: Value, next: State)?, Failure>
) -> Result<[Value], Failure> {
    var values: [Value] = []
    var state = start
    while true {
        switch next(state) {
            case .failure(let error): return .failure(error)
            case .success(nil): return .success(values)
            case .success(let (value, following)?):
                if values.isEmpty {
                    // Most lists have a few values, and this saves the first steps of growth
                    values.reserveCapacity(8)
                }
                values.append(value)
                guard !isLast(value) else {
                    return .success(values)
                }
                state = following
        }
    }
}
