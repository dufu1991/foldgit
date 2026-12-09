import XCTest
@testable import FoldGitCore

final class DiffTests: XCTestCase {
    let raw = """
diff --git a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
index ca7d6df..b9d9984 100644
--- a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
+++ b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
@@ -24,7 +24,7 @@
     "repositoryURL": "https://github.com/onevcat/Kingfisher.git",
     "state": {
       "branch": null,
-          "revision": "7ccfb6cefdb6180cde839310e3dbd5b2d6fefee5",
+          "revision": "20d21b3fd7192a42851d7951453e96b41e4e1ed1",
       "version": "5.13.3"
     }
   }
diff --git a/GitBlamePR/View/DetailFooter.swift b/GitBlamePR/View/DetailFooter.swift
index ec290b6..46b0c19 100644
--- a/GitBlamePR/View/DetailFooter.swift
+++ b/GitBlamePR/View/DetailFooter.swift
@@ -6,6 +6,7 @@
//  Copyright © 2020 dev.aoyama. All rights reserved.
//

+// test
import SwiftUI

struct DetailFooter: View {
@@ -36,6 +37,9 @@ struct DetailFooter: View {
 }
}

+
+
+// test2
struct DetailFooter_Previews: PreviewProvider {
 static var previews: some View {
     Group {
diff --git a/testfile6.txt b/testfile6.txt
new file mode 100644
index 0000000..e69de29
"""

    func testDiffInit() throws {
        let diff = try Diff(raw: raw)
        XCTAssertEqual(diff.fileDiffs.count, 3)
        XCTAssertEqual(diff.fileDiffs.first!.raw, """
diff --git a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
index ca7d6df..b9d9984 100644
--- a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
+++ b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
@@ -24,7 +24,7 @@
     "repositoryURL": "https://github.com/onevcat/Kingfisher.git",
     "state": {
       "branch": null,
-          "revision": "7ccfb6cefdb6180cde839310e3dbd5b2d6fefee5",
+          "revision": "20d21b3fd7192a42851d7951453e96b41e4e1ed1",
       "version": "5.13.3"
     }
   }
"""
        )
        XCTAssertEqual(diff.fileDiffs[1].raw, """
diff --git a/GitBlamePR/View/DetailFooter.swift b/GitBlamePR/View/DetailFooter.swift
index ec290b6..46b0c19 100644
--- a/GitBlamePR/View/DetailFooter.swift
+++ b/GitBlamePR/View/DetailFooter.swift
@@ -6,6 +6,7 @@
//  Copyright © 2020 dev.aoyama. All rights reserved.
//

+// test
import SwiftUI

struct DetailFooter: View {
@@ -36,6 +37,9 @@ struct DetailFooter: View {
 }
}

+
+
+// test2
struct DetailFooter_Previews: PreviewProvider {
 static var previews: some View {
     Group {
"""
        )
        XCTAssertEqual(raw, diff.raw)
        XCTAssertEqual(diff.raw, diff.fileDiffs[0].raw + "\n" + diff.fileDiffs[1].raw + "\n" + diff.fileDiffs[2].raw)
    }

    func testFileDiffInit() throws {
        let fileDiff = try FileDiff(raw: """
diff --git a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
index ca7d6df..b9d9984 100644
--- a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
+++ b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
@@ -24,7 +24,7 @@
         "repositoryURL": "https://github.com/onevcat/Kingfisher.git",
         "state": {
           "branch": null,
-          "revision": "7ccfb6cefdb6180cde839310e3dbd5b2d6fefee5",
+          "revision": "20d21b3fd7192a42851d7951453e96b41e4e1ed1",
           "version": "5.13.3"
         }
       }
@@ -36,6 +37,9 @@ struct DetailFooter: View {
     }
 }

+
+
+// test2
 struct DetailFooter_Previews: PreviewProvider {
     static var previews: some View {
         Group {
"""
        )

        XCTAssertEqual(fileDiff.header, "diff --git a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        XCTAssertEqual(fileDiff.extendedHeaderLines.count, 1)
        XCTAssertEqual(fileDiff.extendedHeaderLines[0], "index ca7d6df..b9d9984 100644")
        XCTAssertEqual(fileDiff.fromFileToFileLines.count, 2)
        XCTAssertEqual(fileDiff.fromFileToFileLines[0], "--- a/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        XCTAssertEqual(fileDiff.fromFileToFileLines[1], "+++ b/GitBlamePR.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        XCTAssertEqual(fileDiff.chunks.count, 2)
        XCTAssertEqual(fileDiff.chunks[0].raw, """
@@ -24,7 +24,7 @@
         "repositoryURL": "https://github.com/onevcat/Kingfisher.git",
         "state": {
           "branch": null,
-          "revision": "7ccfb6cefdb6180cde839310e3dbd5b2d6fefee5",
+          "revision": "20d21b3fd7192a42851d7951453e96b41e4e1ed1",
           "version": "5.13.3"
         }
       }
"""
        )
        XCTAssertEqual(fileDiff.chunks[1].raw, """
@@ -36,6 +37,9 @@ struct DetailFooter: View {
     }
 }

+
+
+// test2
 struct DetailFooter_Previews: PreviewProvider {
     static var previews: some View {
         Group {
"""
        )
    }

    func testDiffInit2() throws {
        let raw = """
diff --git a/GitClient/Models/ShowMedium.swift b/GitClient/Models/ShowMedium.swift
index 88f91e0..1c7669c 100644
--- a/GitClient/Models/ShowMedium.swift
+++ b/GitClient/Models/ShowMedium.swift
@@ -16,6 +16,9 @@ struct ShowMedium {
     var diff: Diff?

     init(raw: String) throws {
+        guard !raw.isEmpty else {
+            throw GenericError(errorDescription: "raw is empty")
+        }
         let spliteDiff = raw.split(separator: "diff", maxSplits: 1)
         guard spliteDiff.count == 2 else {
             let commitInfo = raw

"""
        _ = try Diff(raw: raw)
    }

    func testFileDiffInit2() throws {
        let raw = """
diff --git a/GitClient/Views/DiffView.swift b/GitClient/Views/DiffView.swift
index 347796e..df0715b 100644
--- a/GitClient/Views/DiffView.swift
+++ b/GitClient/Views/DiffView.swift
@@ -59,7 +59,6 @@ struct DiffView: View {
  }
}

-
struct DiffView_Previews: PreviewProvider {
  static var previews: some View {

"""
        let fileDiff = try FileDiff(raw: raw)
        XCTAssertEqual(fileDiff.raw, raw)
    }

    func testChunkInit() {
        let chunk = Chunk(raw: """
@@ -24,7 +24,7 @@
         "repositoryURL": "https://github.com/onevcat/Kingfisher.git",
         "state": {
           "branch": null,
-          "revision": "7ccfb6cefdb6180cde839310e3dbd5b2d6fefee5",
+          "revision": "20d21b3fd7192a42851d7951453e96b41e4e1ed1",
           "version": "5.13.3"
         }
       }
"""
        )

        XCTAssertEqual(chunk.lines.count, 9)
        XCTAssertEqual(chunk.lines[0].kind, Chunk.Line.Kind.header)
        XCTAssertEqual(chunk.lines[0].toFileLineNumber, nil)
        XCTAssertEqual(chunk.lines[1].kind, Chunk.Line.Kind.unchanged)
        XCTAssertEqual(chunk.lines[1].toFileLineNumber, 24)
        XCTAssertEqual(chunk.lines[2].kind, Chunk.Line.Kind.unchanged)
        XCTAssertEqual(chunk.lines[3].kind, Chunk.Line.Kind.unchanged)
        XCTAssertEqual(chunk.lines[4].kind, Chunk.Line.Kind.removed)
        XCTAssertEqual(chunk.lines[4].toFileLineNumber, nil)
        XCTAssertEqual(chunk.lines[5].kind, Chunk.Line.Kind.added)
        XCTAssertEqual(chunk.lines[5].toFileLineNumber, 27)
        XCTAssertEqual(chunk.lines[6].kind, Chunk.Line.Kind.unchanged)
        XCTAssertEqual(chunk.lines[7].kind, Chunk.Line.Kind.unchanged)
        XCTAssertEqual(chunk.lines[8].kind, Chunk.Line.Kind.unchanged)
        XCTAssertEqual(chunk.lines[8].toFileLineNumber, 30)
    }

    func testUnmergedDiffInit() throws{
        let raw = """
* Unmerged path Examples/Examples/ContentView.swift
* Unmerged path README.md
diff --git a/Sources/SyntaxHighlight/Text+Init.swift b/Sources/SyntaxHighlight/Text+Init.swift
index de1d204..181038c 100644
--- a/Sources/SyntaxHighlight/Text+Init.swift
+++ b/Sources/SyntaxHighlight/Text+Init.swift
@@ -1,3 +1,5 @@
+// 2
+
 //
 //  Text+Init.swift
 //  SyntaxHighlight
"""
        let diff = try Diff(raw: raw)
        XCTAssertEqual(diff.fileDiffs.count, 1)
        XCTAssertEqual(diff.fileDiffs.first!.raw, """
diff --git a/Sources/SyntaxHighlight/Text+Init.swift b/Sources/SyntaxHighlight/Text+Init.swift
index de1d204..181038c 100644
--- a/Sources/SyntaxHighlight/Text+Init.swift
+++ b/Sources/SyntaxHighlight/Text+Init.swift
@@ -1,3 +1,5 @@
+// 2
+
 //
 //  Text+Init.swift
 //  SyntaxHighlight
""")
    }

    func testUnmergedAndUnstagedDiffInit() throws {
        let raw = """
diff --cc Examples/Examples/ContentView.swift
index 5bd44b5,3288025..0000000
--- a/Examples/Examples/ContentView.swift
+++ b/Examples/Examples/ContentView.swift
@@@ -1,4 -1,4 +1,8 @@@
++<<<<<<< HEAD
 +// Fuga
++=======
+ // Hoge
++>>>>>>> _test-fixture-conflict
  
  //
  //  ContentView.swift
diff --cc README.md
index b438047,41f6d93..0000000
--- a/README.md
+++ b/README.md
@@@ -1,6 -1,6 +1,10 @@@
  # SyntaxHighlight
  
++<<<<<<< HEAD
 +hey
++=======
+ hi
++>>>>>>> _test-fixture-conflict
  SyntaxHighlight makes TextMate-style syntax highlighting easy for SwiftUI.
  
  <img src="./ScreenShots/js.png" width="380"><img src="./ScreenShots/swift.png" width="380">
"""
        let diff = try Diff(raw: raw)
        XCTAssertEqual(diff.fileDiffs.first!.filePathDisplay, "Examples/Examples/ContentView.swift")
        XCTAssertEqual(diff.fileDiffs.last!.filePathDisplay, "README.md")
    }

    func testStage() throws {
        var diff = try Diff(raw: raw)
        diff.fileDiffs.forEach { fileDiff in
            fileDiff.chunks.forEach { chunk in
                XCTAssertNil(chunk.stage)
            }
        }
        diff = diff.updateAll(stage: true)
        diff.fileDiffs.forEach { fileDiff in
            fileDiff.chunks.forEach { chunk in
                XCTAssertTrue(chunk.stage!)
            }
        }
        diff = diff.updateAll(stage: false)
        diff.fileDiffs.forEach { fileDiff in
            fileDiff.chunks.forEach { chunk in
                XCTAssertFalse(chunk.stage!)
            }
        }
    }

    func testIndexSelectionUsesPathsForWholeFiles() throws {
        let diff = try Diff(raw: raw)
        XCTAssertTrue(diff.indexSelection(staging: true).isEmpty)
        let selection = diff.updateAll(stage: true).indexSelection(staging: true)
        XCTAssertEqual(selection.paths, diff.fileDiffs.map(\.toFilePath))
        XCTAssertEqual(selection.patch, "")
        XCTAssertTrue(diff.updateAll(stage: false).indexSelection(staging: true).isEmpty)
    }

    func testIndexSelectionBuildsPatchForSelectedHunks() throws {
        let diff = try Diff(raw: raw)
        let file = diff.fileDiffs[1]
        let selection = diff.updateChunkStage(file.chunks[1], in: file, stage: true).indexSelection(staging: true)
        XCTAssertEqual(selection.paths, [])
        XCTAssertTrue(selection.patch.hasPrefix(file.header + "\nindex ec290b6..46b0c19 100644\n--- a/GitBlamePR/View/DetailFooter.swift\n+++ b/GitBlamePR/View/DetailFooter.swift\n@@ -36,6 +37,9 @@"))
        XCTAssertFalse(selection.patch.contains("@@ -6,6 +6,7 @@"))
        XCTAssertFalse(selection.patch.hasSuffix("\n"))
    }

    func testUpdateChunkStage() throws {
        let diff = try Diff(raw: raw).updateAll(stage: false)
        let newDiff = diff.updateChunkStage(diff.fileDiffs.first!.chunks.first!, in: diff.fileDiffs.first!, stage: true)
        XCTAssertFalse(diff.fileDiffs.first!.chunks.first!.stage!)
        XCTAssertTrue(newDiff.fileDiffs.first!.chunks.first!.stage!)
    }

    func testUpdateFileDiffStage() throws {
        let diff = try Diff(raw: raw).updateAll(stage: false)
        let newDiff = diff.updateFileDiffStage(diff.fileDiffs[1], stage: true)

        XCTAssertEqual(newDiff.fileDiffs.map { $0.chunks.map(\.stage) }, [[false], [true, true], []])
        XCTAssertTrue(newDiff.fileDiffs[1].chunks.allSatisfy { $0.stage == true })
        XCTAssertNil(newDiff.fileDiffs[1].stage)
    }

    func testIgnoreWhitespaceDiffAndShowArguments() {
        let dir = URL(fileURLWithPath: "/tmp/repo")
        let defaultDiff = GitDiff(directory: dir, commitRange: "HEAD~1..HEAD")
        XCTAssertFalse(defaultDiff.arguments.contains("-w"))

        let ignoreDiff = GitDiff(directory: dir, ignoreWhitespace: true, commitRange: "HEAD~1..HEAD")
        XCTAssertTrue(ignoreDiff.arguments.contains("-w"))

        let defaultShow = GitShow(directory: dir, object: "HEAD")
        XCTAssertFalse(defaultShow.arguments.contains("-w"))

        let ignoreShow = GitShow(directory: dir, object: "HEAD", ignoreWhitespace: true)
        XCTAssertTrue(ignoreShow.arguments.contains("-w"))
    }
}
