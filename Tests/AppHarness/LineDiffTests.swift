import Foundation

func runLineDiffTests() {
    func changes(_ old: String, _ new: String) -> LineDiff.Changes {
        LineDiff.Changes(LineDiff.compare(old: old, new: new) ?? [])
    }

    var empty = changes("same\r\n", "same\n")
    require(empty.count == 0 && empty.move(.next) == nil && empty.move(.previous) == nil)
    var edits = changes("a\nb\nc\nd\ne\nf", "a\nx\ny\nd\nf\ng")
    require(edits.currentRow == nil && edits.position == 0 && edits.count == 3)
    require(edits.move(.next) == 1 && edits.position == 1, "replacement is a single stop")
    require(edits.move(.next) == 6, "deletion has no new line number")
    require(edits.move(.next) == 8, "last insertion")
    require(edits.move(.next) == 1 && edits.move(.previous) == 8, "wrap both ways")
    var single = changes("", "a\nb\n")
    require(single.count == 1 && single.move(.next) == 0 && single.move(.next) == 0)
    var deletion = changes("a\nb\n", "")
    require(deletion.count == 1 && deletion.move(.previous) == 0)
    require(LineDiff.compare(old: "", new: String(repeating: "x\n", count: LineDiff.maximumLines + 1)) == nil)

    let patch = "--- a/code\n+++ b/code\n@@ -8,2 +8,2 @@\n same\r\n---old\r\n+++new\r\n"
        + "@@ -101 +101,2 @@\n context\n+\n\\ No newline at end of file\n"
    let diff = LineDiff.fromPatch(patch)
    require(diff.rows.count == 5)
    require(diff.rows[1].oldNumber == 9 && diff.rows[1].text == "--old")
    require(diff.rows[2].newNumber == 9 && diff.rows[2].text == "++new")
    require(diff.rows[4].newNumber == 102 && diff.rows[4].text.isEmpty)
    var stops = LineDiff.Changes(diff.rows)
    require(stops.move(.previous) == 4 && stops.move(.previous) == 1)
    let separated = LineDiff.fromPatch("@@ -2 +2 @@\n-a\n+b\n@@ -900 +900 @@\n-c\n+d\n")
    var separateStops = LineDiff.Changes(separated.rows)
    require(separateStops.move(.next) == 0 && separateStops.move(.next) == 2, "no shared context")
    require(LineDiff.fromPatch("Binary files a/icon and b/icon differ\n").isBinary)
    require(LineDiff.fromPatch(patch + "… diff cut at 123 bytes of 456\n").truncated)
    print("ok: LineDiff")
}
