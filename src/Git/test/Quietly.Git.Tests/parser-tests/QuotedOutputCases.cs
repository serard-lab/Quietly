using System.Text;
using Quietly.Git;

/// <summary>Quoted paths that the output handler of the module decodes, and every line it must leave as Git wrote it.</summary>
internal static class QuotedOutputCases
{
    /// <summary>Registers the line shapes of each command, the paths that stay quoted and a generated round trip.</summary>
    /// <param name="test">Existing compiled runner.</param>
    internal static void Run(Action<string, Action> test)
    {
        test("status lines name their quoted paths as text in the short, porcelain and long forms", () =>
        {
            var status = new GitQuotedOutput("status", []);
            (string Line, string? Expected)[] lines =
            [
                ("?? \"St\\303\\251phane.txt\"", "?? Stéphane.txt"),
                (" M \"we\\\"ird.txt\"", " M we\"ird.txt"),
                ("R  \"a\\\\b\" -> \"c\\303\\251\"", "R  a\\b -> cé"),
                ("1 .M N... 100644 100644 100644 abc abc \"d\\303\\251 f\"", "1 .M N... 100644 100644 100644 abc abc dé f"),
                ("2 R. N... 100644 100644 100644 abc abc R100 \"n\\303\\251\"\t\"o\\303\\251\"", "2 R. N... 100644 100644 100644 abc abc R100 né\toé"),
                ("\tmodified:   \"St\\303\\251phane.txt\"", "\tmodified:   Stéphane.txt"),
                ("\t\"St\\303\\251phane.txt\"", "\tStéphane.txt"),
                // Nothing to decode: no quote, quotes without an escape, and the advice Git prints.
                ("?? plain.txt", null), ("?? \"a b.txt\"", null), ("  (use \"git add <file>...\" to include in what will be committed)", null), ("## main...origin/main", null), ("", null),
            ];
            foreach (var (line, expected) in lines) Require(status.Decode(line) == expected, "Status line <" + line + ">: " + status.Decode(line));
        });
        test("patch headers and path lists name their quoted paths as text, and a body, a message or a field that only holds a quote keep theirs", () =>
        {
            foreach (string command in new[] { "diff", "diff-tree", "diff-index", "diff-files", "log", "show", "whatchanged", "stash", "ls-files", "ls-tree" })
            {
                var paths = new GitQuotedOutput(command, ["--stat", "HEAD"]);
                (string Line, string? Expected)[] lines =
                [
                    ("diff --git \"a/d\\303\\251\" \"b/d\\303\\251\"", "diff --git a/dé b/dé"),
                    ("diff --cc \"d\\303\\251\"", "diff --cc dé"), ("diff --combined \"d\\303\\251\"", "diff --combined dé"),
                    ("--- \"a/d\\303\\251\"", "--- a/dé"), ("+++ \"b/d\\303\\251\"", "+++ b/dé"),
                    ("rename from \"d\\303\\251\"", "rename from dé"), ("rename to \"d\\303\\251\"", "rename to dé"),
                    ("copy from \"d\\303\\251\"", "copy from dé"), ("copy to \"d\\303\\251\"", "copy to dé"),
                    ("Binary files \"a/d\\303\\251\" and \"b/d\\303\\251\" differ", "Binary files a/dé and b/dé differ"),
                    ("M\t\"d\\303\\251\"", "M\tdé"), ("R100\t\"o\\303\\251\"\t\"n\\303\\251\"", "R100\toé\tné"), ("1\t2\t\"d\\303\\251\"", "1\t2\tdé"),
                    ("100644 blob abc\t\"d\\303\\251\"", "100644 blob abc\tdé"), ("\"d\\303\\251\"", "dé"),
                    // A list names a path as a whole field: a quote after a space belongs to a message or to a prose line.
                    ("    Fix \"C:\\\\temp\" handling", null), ("abc123 Fix \"a\\\\b\"", null), ("index \"a\\\\b\"..def", null), ("M\tsee \"a\\\\b\"", null), ("M\t\"a\\\\b\" x", null),
                ];
                foreach (var (line, expected) in lines) Require(paths.Decode(line) == expected, command + " line <" + line + ">: " + paths.Decode(line));
            }
        });
        test("the body of a hunk is left as written until a line that cannot belong to it", () =>
        {
            var patch = new GitQuotedOutput("diff", []);
            const string quoted = "\"a\\\\b\"";
            Require(patch.Decode(quoted) == "a\\b", "A path before any hunk");
            Require(patch.Decode("@@ -1,3 +1,3 @@ " + quoted) is null, "The header of a hunk");
            foreach (string body in new[] { "+" + quoted, "-" + quoted, " " + quoted, "+\t" + quoted, "\\ No newline at end of file", "", "+++ " + quoted, "--- " + quoted })
                Require(patch.Decode(body) is null, "Hunk body <" + body + ">: " + patch.Decode(body));
            // The header of the next file ends the hunk, and the lines after it are read again.
            Require(patch.Decode("diff --git \"a/a\\\\b\" \"b/a\\\\b\"") == "diff --git a/a\\b b/a\\b" && patch.Decode("--- \"a/a\\\\b\"") == "--- a/a\\b" && patch.Decode(quoted) == "a\\b", "Lines after a hunk");
            // A combined hunk starts a body too.
            Require(patch.Decode("@@@ -1 -1 +1 @@@") is null && patch.Decode("++" + quoted) is null && patch.Decode("M\t" + quoted) == "M\ta\\b", "A combined hunk");
            // Status shows a patch with -v: its body is left alone there as well.
            var status = new GitQuotedOutput("status", ["-v"]);
            Require(status.Decode("@@ -1 +1 @@") is null && status.Decode("+x = " + quoted) is null && status.Decode("?? " + quoted) == "?? a\\b", "A patch in a status");
        });
        test("a blame names the quoted path of its filename line only, and a command that names no path is left as written", () =>
        {
            foreach (string command in new[] { "blame", "annotate" })
            {
                var blame = new GitQuotedOutput(command, ["--line-porcelain"]);
                Require(Text(blame.Decode(Bytes("filename \"d\\303\\251 f\""))) == "filename dé f", command + " filename line");
                foreach (string other in new[] { "\t\"a\\\\b\"", "summary \"a\\\\b\"", "\"a\\\\b\"", "previous abc \"a\\\\b\"", "filename plain" })
                    Require(blame.Decode(Bytes(other)) is null && blame.Decode(other) is null, command + " line <" + other + ">");
            }
            (string? Command, string[] Arguments)[] silent = [(null, []), ("grep", []), ("cat-file", ["-p"]), ("show", ["HEAD:file.json"]), ("show", ["--stat", "v1:a/b"]), ("config", ["--list"])];
            foreach (var (command, arguments) in silent)
            {
                var none = new GitQuotedOutput(command, arguments);
                foreach (string line in new[] { "\"a\\\\b\"", "?? \"a\\\\b\"", "diff --git \"a/a\\\\b\" \"b/a\\\\b\"", "filename \"a\\\\b\"" })
                    Require(none.Decode(line) is null && none.Decode(Bytes(line)) is null, (command ?? "no command") + " line <" + line + ">");
            }
            // An option that holds a colon names no file, and show then reads a commit.
            Require(new GitQuotedOutput("show", ["--format=%H:%s", "HEAD"]).Decode("M\t\"a\\\\b\"") == "M\ta\\b", "show with a colon in an option");
        });
        test("a path that cannot stand unquoted in its line keeps its quoted form", () =>
        {
            var status = new GitQuotedOutput("status", []);
            string[] kept =
            [
                "?? \"a\\tb\"", "?? \"a\\nb\"", "?? \"a\\rb\"", "?? \"a\\ab\"", "?? \"a\\bb\"", "?? \"a\\fb\"", "?? \"a\\vb\"",   // named control characters
                "?? \"a\\001b\"", "?? \"a\\037b\"", "?? \"a\\177b\"",       // control bytes written in octal
                "?? \"\\\"quoted\\\"\"",                                    // unquoted it would start with a quote
                "?? \"a\\377b\"", "?? \"\\303\"", "?? \"\\303(\"",          // bytes that are not UTF-8
                "?? \"a\\8b\"", "?? \"a\\30\"", "?? \"a\\3x0\"", "?? \"a\\30x\"", "?? \"a\\qb\"", "?? \"a\\\\b", "?? \"a\\", "?? \"a\\\\b\"x", "??\"a\\\\b\"", "?? \"\"",
            ];
            foreach (string line in kept) Require(status.Decode(line) is null && status.Decode(Bytes(line)) is null, "Kept line <" + line + ">: " + status.Decode(line));
            // The highest and lowest bytes a path may hold unquoted, and a path next to one that stays quoted.
            Require(status.Decode("?? \"\\040\\176\\\\\"") == "??  ~\\", "Printable bounds: " + status.Decode("?? \"\\040\\176\\\\\""));
            Require(status.Decode("R  \"a\\tb\" -> \"c\\\\d\"") == "R  \"a\\tb\" -> c\\d" && status.Decode("R  \"c\\\\d\" -> \"a\\tb\" x") == "R  c\\d -> \"a\\tb\" x", "A decoded path next to a kept one");
            Require(status.Decode("?? \"\\360\\237\\231\\202\\\"\"") == "?? 🙂\"", "A path of four UTF-8 bytes: " + status.Decode("?? \"\\360\\237\\231\\202\\\"\""));
        });
        test("generated paths round-trip through Git's quoting when they can stand unquoted (seed 81173)", () =>
        {
            var random = new Random(81173);
            string[] pieces = ["a", "é", "漢", "🙂", " ", "\"", "\\", "-", ".txt", "/"];
            for (int iteration = 0; iteration < 500; iteration++)
            {
                string path = string.Concat(Enumerable.Range(0, random.Next(1, 9)).Select(_ => pieces[random.Next(pieces.Length)]));
                bool quotePath = random.Next(2) == 0;
                string quoted = Quote(path, quotePath);
                // Git quotes a path only when it must; one it wrote plainly has nothing to decode.
                bool decodes = quoted.Contains('\\') && !path.StartsWith('"');
                var status = new GitQuotedOutput("status", []);
                string? actual = status.Decode("?? " + quoted);
                Require(actual == (decodes ? "?? " + path : null), $"Path <{path}> quoted <{quoted}> at seed 81173 iteration {iteration}: {actual}");
                byte[]? bytes = new GitQuotedOutput("ls-files", []).Decode(Bytes(quoted));
                Require((bytes is null ? null : Text(bytes)) == (decodes ? path : null), $"Bytes of <{quoted}> at seed 81173 iteration {iteration}");
            }
        });
    }

    /// <summary>Quotes a path as Git does: always in quotes here, with octal for non-ASCII bytes when core.quotePath is on.</summary>
    private static string Quote(string path, bool quotePath)
    {
        bool needed = path.Contains('"') || path.Contains('\\') || (quotePath && path.Any(item => item > 127));
        if (!needed) return path.Contains(' ') ? "\"" + path + "\"" : path;
        var text = new StringBuilder("\"");
        foreach (byte item in Encoding.UTF8.GetBytes(path))
        {
            if (item is (byte)'"' or (byte)'\\') text.Append('\\').Append((char)item);
            else if (item > 127 && quotePath) text.Append('\\').Append(Convert.ToString(item, 8));
            else text.Append((char)item);
        }
        // Bytes above 127 kept as they are were appended as Latin-1 characters: read them back as the UTF-8 they are.
        return Encoding.UTF8.GetString(Encoding.Latin1.GetBytes(text.Append('"').ToString()));
    }

    /// <summary>Encodes an authored UTF-8 line.</summary>
    private static byte[] Bytes(string text) => Encoding.UTF8.GetBytes(text);

    /// <summary>Decodes a UTF-8 line, or returns null for none.</summary>
    private static string? Text(byte[]? bytes) => bytes is null ? null : Encoding.UTF8.GetString(bytes);

    /// <summary>Asserts a business invariant.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new Exception(message); }
}
