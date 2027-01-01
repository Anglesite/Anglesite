/// The descriptions of a list of images, as the editors on the Mac and on iPhone keep them: one for
/// each image, in the same order.
public enum ImageDescriptionList {
    /// One description for each of `count` images. The file can have fewer, or some left over from an
    /// image that somebody took out by hand.
    public static func shown(_ descriptions: [String], count: Int) -> [String] {
        (0..<count).map { descriptions.indices.contains($0) ? descriptions[$0] : "" }
    }

    /// `descriptions` with nothing at the end for the images that have none, so a list with no words
    /// at all is empty.
    public static func stored(_ descriptions: [String]) -> [String] {
        let last = descriptions.lastIndex { !$0.allSatisfy(\.isWhitespace) }
        return last.map { Array(descriptions[...$0]) } ?? []
    }
}
