using System.Diagnostics;
using System.Globalization;
using System.Text;
using Quietly;

/// <summary>The skip and only patterns of a Watch: literal examples, properties, fuzzing, pattern files and a comparison with Git.</summary>
internal static class WatchFilterCases
{
    /// <summary>Fixed seed retained so any failing generated value can be replayed.</summary>
    private const int Seed = 20261227;

    /// <summary>Base folder of the patterns that need no file: nothing is read from it.</summary>
    private static string Root => Path.Combine(Path.GetTempPath(), "quiet-filter-base");

    /// <summary>Registers the cases.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("watch patterns follow the documented ignore-file rules, one literal example each", () =>
        {
            (string[] Patterns, string Path, bool Directory, bool Matched)[] examples =
            [
                (["a.txt"], "a.txt", false, true), (["a.txt"], "x/y/a.txt", false, true), (["a.txt"], "a.txtx", false, false), (["a.txt"], "aXtxt", false, false),
                (["/a.txt"], "a.txt", false, true), (["/a.txt"], "x/a.txt", false, false),
                (["x/a.txt"], "x/a.txt", false, true), (["x/a.txt"], "y/x/a.txt", false, false),
                (["obj/"], "obj", true, true), (["obj/"], "obj", false, false), (["obj/"], "obj/x.dll", false, true), (["obj/"], "src/obj/x/y", false, true),
                (["*.log"], "a.log", false, true), (["*.log"], "d/a.log", false, true), (["*.log"], "a.log/x", false, true), (["*.log"], "alog", false, false),
                (["a?c"], "abc", false, true), (["a?c"], "ac", false, false), (["a?c"], "abbc", false, false),
                (["/a*c"], "abbc", false, true), (["/a*c"], "a/c", false, false), (["/a?c"], "a/c", false, false),
                (["**/foo"], "foo", false, true), (["**/foo"], "x/y/foo", false, true), (["**/foo"], "xfoo", false, false),
                (["foo/**"], "foo/x", false, true), (["foo/**"], "foo/x/y", false, true), (["foo/**"], "foo", true, false),
                (["a/**/b"], "a/b", false, true), (["a/**/b"], "a/x/b", false, true), (["a/**/b"], "a/x/y/b", false, true), (["a/**/b"], "a/xb", false, false),
                (["a/***/b"], "a/x/y/b", false, true),
                (["a/**b"], "a/xb", false, true), (["a/**b"], "a/x/b", false, false), (["a/x**/b"], "a/xy/b", false, true), (["a/x**/b"], "a/xy/z/b", false, false),
                (["a/*/b"], "a/x/b", false, true), (["a/*/b"], "a/x/y/b", false, false),
                (["a**"], "abc", false, true), (["a**"], "x/abc", false, true), (["a**"], "bc", false, false),
                (["[ab].txt"], "a.txt", false, true), (["[ab].txt"], "c.txt", false, false),
                (["[!ab].txt"], "c.txt", false, true), (["[!ab].txt"], "a.txt", false, false), (["[^ab].txt"], "c.txt", false, true), (["[^ab].txt"], "b.txt", false, false),
                (["[a-c]x"], "bx", false, true), (["[a-c]x"], "dx", false, false),
                (["[]a]x"], "]x", false, true), (["[]a]x"], "ax", false, true), (["[]a]x"], "bx", false, false),
                (["[a-]x"], "-x", false, true), (["[a-]x"], "ax", false, true), (["[a-]x"], "bx", false, false),
                (["[!a]x"], "!x", false, true), (["[^a]x"], "^x", false, true),
                (["[c-a]x"], "bx", false, false), (["[c-a]x"], "x", false, false), (["[c-ab]x"], "bx", false, true),
                (["[\\]]x"], "]x", false, true), (["[a\\-c]x"], "-x", false, true), (["[a\\-c]x"], "bx", false, false),
                (["[[]x"], "[x", false, true), (["[\\^a]x"], "^x", false, true), (["[a^]x"], "^x", false, true),
                (["[a-\\c]x"], "bx", false, true),
                (["/x[+-0]y"], "x.y", false, true), (["/x[+-0]y"], "x/y", false, false), (["/x[!a]y"], "xby", false, true), (["/x[!a]y"], "x/y", false, false),
                (["\\#a"], "#a", false, true), (["\\!a"], "!a", false, true), (["a\\*"], "a*", false, true), (["a\\*"], "ab", false, false),
                (["a   "], "a", false, true), (["a b  "], "a b", false, true), (["a\\ "], "a", false, false),
                (["a.b"], "aXb", false, false), (["a+b"], "a+b", false, true), (["a+b"], "aab", false, false), (["a(b"], "a(b", false, true), (["a$b|c{d"], "a$b|c{d", false, true),
                (["*.log", "!keep.log"], "keep.log", false, false), (["*.log", "!keep.log"], "x.log", false, true), (["!keep.log", "*.log"], "keep.log", false, true),
                (["obj/", "!obj/keep.txt"], "obj/keep.txt", false, true), (["*", "!keep"], "keep", false, false), (["*", "!keep/"], "keep", false, true),
                (["#a", "", "   "], "#a", false, false),
            ];
            foreach (var (patterns, path, directory, matched) in examples)
                Require(Skipped(patterns, path, directory, ignoreCase: false) == matched, $"{string.Join(" , ", patterns)} on {path}{(directory ? "/" : "")}: expected {matched}");

            Require(!Skipped(["A.TXT"], "a.txt", false, ignoreCase: false) && Skipped(["A.TXT"], "a.txt", false, ignoreCase: true), "The case rule did not follow its argument");
            Require(Skipped(["[A-C]x", "SRC/"], "bX", false, ignoreCase: true) && Skipped(["SRC/"], "src/a", false, ignoreCase: true) && !Skipped(["SRC/"], "src/a", false, ignoreCase: false), "A class or a folder ignored the case rule");
            Require(Skipped(["a\nb"], "a\nb", false, ignoreCase: false) && Skipped(["a?b"], "a\nb", false, ignoreCase: false) && Skipped(["a*"], "a\n\n", false, ignoreCase: false)
                && Skipped(["[!x]"], "\n", false, ignoreCase: false) && Skipped(["/**"], "a\nb/c", false, ignoreCase: false), "A line break in a name was not an ordinary character");

            // Names are compared alike whatever the language of the user: Turkish pairs I with a dotless i.
            CultureInfo culture = CultureInfo.CurrentCulture;
            try
            {
                CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("tr-TR");
                Require(Skipped(["FILE"], "file", false, ignoreCase: true), "The language of the user changed how names compare");
            }
            catch (CultureNotFoundException) { /* A host in invariant mode has no other language to test. */ }
            finally { CultureInfo.CurrentCulture = culture; }

            // Windows cannot hold a name that ends with a space or holds a backslash or a colon: these names are matched without a path.
            (string Pattern, string Name, bool Matched)[] names =
            [
                ("a\\ ", "a ", true), ("a\\  ", "a ", true), ("a\\ \\ ", "a  ", true), ("a \\ ", "a  ", true), ("a\\ ", "a", false),
                ("[\\]]x", "\\x", false), ("[\\\\]x", "\\x", true), ("[\\\\]x", "]x", false), ("a\\\\b", "a\\b", true), ("a\\b", "ab", true),
                ("[a:]x", ":x", true), ("[a:]x", "ax", true), ("[a:]x", "bx", false),
            ];
            foreach (var (pattern, name, matched) in names)
                Require(WatchPattern.Parse(pattern, false)!.Expression.IsMatch(name) == matched, $"{pattern} on the name '{name}': expected {matched}");
            if (OperatingSystem.IsWindows())
            {
                // Another drive has no path relative to the base: no pattern applies to it.
                string drive = char.ToUpperInvariant(Root[0]) == 'Q' ? "R:" : "Q:";
                Require(!new WatchPathFilter([], [new WatchPatternSet(Root, [WatchPattern.Parse("src/", false)!])]).IsWatched(drive + "\\src\\a.cs", false), "A path on another drive matched a pattern");
            }

            foreach (string invalid in new[] { "!", "/", "!/", "//", "[", "a[b", "[]", "[a-", "[a\\", "a\\", "[!", "\\" })
                Require(Refused(() => WatchPattern.Parse(invalid, false)) == "InvalidWatchPattern: " + invalid, "A pattern that can match nothing was accepted: " + invalid);
            Require(Refused(() => WatchPattern.Parse("[[:alpha:]]", false)) == "UnsupportedWatchPattern: [[:alpha:]]" && Refused(() => WatchPattern.Parse("a[b[:digit:]]", true)) == "UnsupportedWatchPattern: a[b[:digit:]]",
                "A named character class was accepted");
            Require(WatchPattern.Parse("[[a]", false) is not null && WatchPattern.Parse("[a[]", false) is not null, "An opening bracket inside a class was read as a named class");
            return Task.CompletedTask;
        });

        await run("a Watch keeps a path that matches its only patterns and none of its skip patterns, each source from its own base", () =>
        {
            string root = Root, other = Path.Combine(Path.GetTempPath(), "quiet-filter-other");
            string At(string start, params string[] parts) => Path.Combine([start, .. parts]);
            WatchPathFilter everything = WatchPathFilter.Create([root], [], [], [], [], false);
            Require(everything.IsWatched(At(root, "a"), false) && everything.IsWatched(At(other, "a"), true) && everything.IsWatched(root, true), "A filter without patterns dropped a path");

            WatchPathFilter both = WatchPathFilter.Create([root], ["*.tmp"], [], ["src/", "*.md"], [], false);
            Require(both.IsWatched(At(root, "src", "a.cs"), false) && both.IsWatched(At(root, "src"), true) && both.IsWatched(At(root, "doc", "a.md"), false), "An only pattern did not keep its paths");
            Require(!both.IsWatched(At(root, "src", "a.tmp"), false) && !both.IsWatched(At(root, "doc", "a.txt"), false) && !both.IsWatched(At(root, "src"), false), "A skipped or unlisted path was kept");
            // Outside every base no pattern applies: nothing skips the path, and nothing lists it either.
            Require(!both.IsWatched(At(other, "src", "a.cs"), false) && !both.IsWatched(root, true) && !both.IsWatched(Path.GetDirectoryName(root)!, true), "A path outside the base matched an only pattern");
            WatchPathFilter skipOnly = WatchPathFilter.Create([root], ["*.tmp", "..x"], [], [], [], false);
            Require(skipOnly.IsWatched(At(other, "a.tmp"), false) && !skipOnly.IsWatched(At(root, "a.tmp"), false) && !skipOnly.IsWatched(At(root, "..x"), false), "A skip pattern reached outside its base or missed a name that starts with dots");
            Require(skipOnly.IsWatched(At(root + "x", "a.tmp"), false), "A folder whose name starts like the base was taken for the base");

            // The base itself and the folder above it have no name for a pattern to match, not even for one that matches every name.
            WatchPathFilter all = WatchPathFilter.Create([root], ["*"], [], [], [], false);
            Require(all.IsWatched(root, true) && all.IsWatched(Path.GetDirectoryName(root)!, true) && !all.IsWatched(At(root, "a"), false), "A pattern matched the base itself or the folder above it");

            WatchPathFilter two = WatchPathFilter.Create([root, other], ["/top"], [], [], [], false);
            Require(!two.IsWatched(At(root, "top"), false) && !two.IsWatched(At(other, "top"), false) && two.IsWatched(At(other, "x", "top"), false), "Inline patterns were not applied from each base");

            Require(Refused(() => WatchPathFilter.Create([root], ["#x"], [], [], [], false)) == "InvalidWatchPattern: #x" && Refused(() => WatchPathFilter.Create([root], [], [], [" "], [], false)) == "InvalidWatchPattern:  ",
                "An inline comment or blank pattern was accepted");
            Require(Refused(() => WatchPathFilter.Create([root], ["a", "!"], [], [], [], false)) == "InvalidWatchPattern: !", "An invalid inline pattern after a valid one was accepted");
            return Task.CompletedTask;
        });

        await run("a pattern file is read like an ignore file, from its own folder, within its size and as strict UTF-8", () =>
        {
            string directory = Path.Combine(Path.GetTempPath(), "quiet-filter-" + Guid.NewGuid().ToString("N"));
            string sub = Path.Combine(directory, "sub");
            Directory.CreateDirectory(sub);
            try
            {
                string file = Path.Combine(sub, "ignore.txt");
                File.WriteAllBytes(file, [0xEF, 0xBB, 0xBF, .. Encoding.UTF8.GetBytes("# comment\r\n/build\r\n\r\n*.tmp   \r\n!keep.tmp\nlast")]);
                WatchPathFilter filter = WatchPathFilter.Create([directory], [], [file], [], [], false);
                Require(!filter.IsWatched(Path.Combine(sub, "build"), false) && !filter.IsWatched(Path.Combine(sub, "x", "a.tmp"), false) && !filter.IsWatched(Path.Combine(sub, "last"), false),
                    "A pattern of the file was lost: byte order mark, line ending or trailing spaces");
                Require(filter.IsWatched(Path.Combine(sub, "keep.tmp"), false) && filter.IsWatched(Path.Combine(sub, "x", "build"), false) && filter.IsWatched(Path.Combine(sub, "# comment"), false), "A negation, an anchor or a comment was misread");
                Require(filter.IsWatched(Path.Combine(directory, "build"), false) && filter.IsWatched(Path.Combine(directory, "a.tmp"), false), "The patterns of a file reached above its folder");

                // The inline patterns come after the files, and a later file after an earlier one: the last match decides.
                string second = Path.Combine(directory, "second.txt");
                File.WriteAllText(second, "!sub/x/a.tmp\nsub/keep.tmp\n");
                WatchPathFilter ordered = WatchPathFilter.Create([directory], ["!sub/keep.tmp"], [file, second], [], [], false);
                Require(ordered.IsWatched(Path.Combine(sub, "x", "a.tmp"), false) && ordered.IsWatched(Path.Combine(sub, "keep.tmp"), false) && !ordered.IsWatched(Path.Combine(sub, "y", "a.tmp"), false), "A later source did not decide");
                WatchPathFilter reversed = WatchPathFilter.Create([directory], [], [second, file], [], [], false);
                Require(!reversed.IsWatched(Path.Combine(sub, "x", "a.tmp"), false) && reversed.IsWatched(Path.Combine(sub, "keep.tmp"), false), "The order of the files did not count");
                WatchPathFilter listed = WatchPathFilter.Create([directory], [], [], [], [file], false);
                Require(listed.IsWatched(Path.Combine(sub, "build"), false) && !listed.IsWatched(Path.Combine(sub, "other"), false), "An only file did not list its paths");
                string empty = Path.Combine(directory, "empty.txt");
                File.WriteAllText(empty, "# nothing\n");
                Require(!WatchPathFilter.Create([directory], [], [], [], [empty], false).IsWatched(Path.Combine(directory, "a"), false), "An only file without a pattern kept a path");
                Require(WatchPathFilter.ReadFile(empty, false).Length == 0 && WatchPathFilter.ReadFile(file, false).Length == 4, "Blank lines or comments became patterns");
                Require(WatchPathFilter.ReadFile(file, true)[1].Expression.IsMatch("A.TMP") && !WatchPathFilter.ReadFile(file, false)[1].Expression.IsMatch("A.TMP"), "A pattern file ignored the case rule");

                string large = Path.Combine(directory, "large.txt");
                File.WriteAllBytes(large, Enumerable.Repeat((byte)'#', WatchPathFilter.MaximumFileBytes).ToArray());
                Require(WatchPathFilter.MaximumFileBytes == 1048576 && WatchPathFilter.ReadFile(large, false).Length == 0, "A file of the largest size was refused");
                File.AppendAllText(large, "#");
                Require(Refused(() => WatchPathFilter.ReadFile(large, false)) == "WatchPatternFileTooLarge: " + large, "A file over the limit was read");
                string missing = Path.Combine(directory, "missing.txt"), nowhere = Path.Combine(directory, "none", "missing.txt");
                Require(Refused(() => WatchPathFilter.ReadFile(missing, false)) == "WatchPatternFileNotFound: " + missing && Refused(() => WatchPathFilter.ReadFile(nowhere, false)) == "WatchPatternFileNotFound: " + nowhere,
                    "A missing pattern file had no code of its own");
                string binary = Path.Combine(directory, "binary.txt");
                File.WriteAllBytes(binary, [(byte)'a', 0xFF, (byte)'\n']);
                Require(Refused(() => WatchPathFilter.ReadFile(binary, false)) == "WatchPatternFileInvalid: " + binary, "Invalid UTF-8 was read");
                string broken = Path.Combine(directory, "broken.txt");
                File.WriteAllText(broken, "ok\n[\n");
                Require(Refused(() => WatchPathFilter.Create([directory], [], [broken], [], [], false)) == "InvalidWatchPattern: [", "An invalid pattern of a file was accepted");
            }
            finally { Directory.Delete(directory, true); }
            return Task.CompletedTask;
        });

        await run("generated watch patterns keep their rules: a folder covers its content, a negation restores, an anchor stays at the top", () =>
        {
            var random = new Random(Seed);
            // No dot: Windows drops the dots that end a name.
            string Name() => new(Enumerable.Range(0, random.Next(1, 6)).Select(_ => "abcxyz-_"[random.Next(8)]).ToArray());
            for (int round = 0; round < 300; round++)
            {
                string folder = "d" + Name(), file = "f" + Name();
                string[] between = Enumerable.Range(0, random.Next(0, 4)).Select(_ => "m" + Name()).ToArray();
                string above = string.Join("/", Enumerable.Range(0, random.Next(0, 3)).Select(_ => "u" + Name()).Append(folder));
                string inside = string.Join("/", between.Prepend(above).Append(file));
                string context = $"round {round}: {inside}";
                Require(Skipped([folder + "/"], inside, false, false) && Skipped([folder + "/"], above, true, false) && !Skipped([folder + "/"], above, false, false), "A skipped folder did not cover its content, " + context);
                Require(Skipped([file], inside, false, false) && !Skipped([file, "!" + file], inside, false, false) && Skipped([file, "!" + file, file], inside, false, false), "A negation did not restore the path, " + context);
                Require(Skipped(["/" + file], file, false, false) && !Skipped(["/" + file], "t" + Name() + "/" + file, false, false), "An anchored pattern matched below the top, " + context);
                Require(Skipped(["**/" + file], inside, false, false) && Skipped(["/" + above + "/**"], inside, false, false) && Skipped(["*" + file[1..]], inside, false, false) == true, "A wildcard lost a generated name, " + context);
            }
            return Task.CompletedTask;
        });

        await run("fuzzed watch patterns and pattern files raise only their typed codes, and every match returns", () =>
        {
            var random = new Random(Seed);
            const string alphabet = "ab/*?[]!^-\\ #.\n\r";
            string directory = Path.Combine(Path.GetTempPath(), "quiet-filter-fuzz-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(directory);
            try
            {
                string file = Path.Combine(directory, "patterns.txt");
                for (int round = 0; round < 400; round++)
                {
                    string line = new(Enumerable.Range(0, random.Next(0, 12)).Select(_ => alphabet[random.Next(alphabet.Length - 2)]).ToArray());
                    string path = string.Join("/", Enumerable.Range(0, random.Next(1, 4)).Select(_ => new string(Enumerable.Range(0, random.Next(1, 4)).Select(_ => "ab]!-^"[random.Next(6)]).ToArray())));
                    try { _ = new WatchPathFilter([new WatchPatternSet(Root, WatchPattern.Parse(line, round % 2 == 0) is { } pattern ? [pattern] : [])], []).IsWatched(Path.Combine(Root, path), round % 3 == 0); }
                    catch (InvalidOperationException error) when (error.Message == "InvalidWatchPattern: " + line || error.Message == "UnsupportedWatchPattern: " + line) { }

                    byte[] bytes = new byte[random.Next(0, 40)];
                    for (int index = 0; index < bytes.Length; index++) bytes[index] = random.Next(8) == 0 ? (byte)random.Next(256) : (byte)alphabet[random.Next(alphabet.Length)];
                    File.WriteAllBytes(file, bytes);
                    try { _ = WatchPathFilter.Create([directory], [], [file], [], [file], round % 2 == 0).IsWatched(Path.Combine(directory, path), false); }
                    catch (InvalidOperationException error) when (error.Message == "WatchPatternFileInvalid: " + file || error.Message.StartsWith("InvalidWatchPattern: ", StringComparison.Ordinal)
                        || error.Message.StartsWith("UnsupportedWatchPattern: ", StringComparison.Ordinal)) { }
                }
            }
            finally { Directory.Delete(directory, true); }
            return Task.CompletedTask;
        });

        await run("generated ignore files skip the paths that Git ignores, from the top of a repository and from a folder below", () =>
        {
            // Git is the independent oracle: its check-ignore command judges the same files with the same patterns.
            var random = new Random(Seed);
            string repository = Path.Combine(Path.GetTempPath(), "quiet-filter-git-" + Guid.NewGuid().ToString("N"));
            Directory.CreateDirectory(repository);
            try
            {
                string configuration = Path.Combine(repository, "empty.gitconfig");
                File.WriteAllText(configuration, "");
                Git(repository, configuration, null, "init", "--quiet");
                string[] names = ["a", "b", "ab", "ba", "a.c", "b.c", "Ab", "c"];
                string[] pieces = ["a", "b", "c", "ab", ".c", "*", "?", "[ab]", "[!a]", "[a-b]", "**", "A"];
                string top = "*.c\n!b.c\nba/\n";
                File.WriteAllText(Path.Combine(repository, ".gitignore"), top);
                var rounds = new List<(string Folder, string Patterns, List<(string Path, bool Directory)> Entries)>();
                for (int round = 0; round < 60; round++)
                {
                    string folder = "r" + round;
                    var lines = new List<string>();
                    for (int count = random.Next(1, 5); count > 0; count--)
                    {
                        string body = string.Join(random.Next(3) == 0 ? "/" : "", Enumerable.Range(0, random.Next(1, 4)).Select(_ => pieces[random.Next(pieces.Length)]));
                        lines.Add((random.Next(4) == 0 ? "!" : "") + (random.Next(4) == 0 ? "/" : "") + body + (random.Next(4) == 0 ? "/" : ""));
                    }
                    // One entry per name whatever its case, so the same tree exists on a file system that ignores case.
                    var entries = new List<(string Path, bool Directory)>();
                    void Fill(string parent, int depth)
                    {
                        foreach (string name in names.OrderBy(_ => random.Next()).Take(random.Next(1, 4)).DistinctBy(name => name.ToLowerInvariant()))
                        {
                            bool isFolder = depth < 2 && random.Next(2) == 0;
                            entries.Add((parent + "/" + name, isFolder));
                            if (isFolder) { Directory.CreateDirectory(Path.Combine(repository, parent, name)); Fill(parent + "/" + name, depth + 1); }
                            else File.WriteAllText(Path.Combine(repository, parent, name), "");
                        }
                    }
                    Directory.CreateDirectory(Path.Combine(repository, folder));
                    Fill(folder, 0);
                    File.WriteAllText(Path.Combine(repository, folder, ".gitignore"), string.Join("\n", lines) + "\n");
                    rounds.Add((folder, string.Join("\n", lines), entries));
                }
                string input = string.Join("\n", rounds.SelectMany(round => round.Entries).Select(entry => entry.Path)) + "\n";
                foreach (bool ignoreCase in new[] { false, true })
                {
                    var ignored = new HashSet<string>(Git(repository, configuration, input, "-c", "core.ignorecase=" + (ignoreCase ? "true" : "false"), "check-ignore", "--no-index", "--stdin")
                        .Split('\n', StringSplitOptions.RemoveEmptyEntries).Select(line => line.TrimEnd('\r')), StringComparer.Ordinal);
                    int total = rounds.Sum(round => round.Entries.Count);
                    Require(ignored.Count > 50 && total - ignored.Count > 50, $"Git ignored {ignored.Count} of {total} generated paths: too few on one side for the comparison to mean anything");
                    WatchPattern[] shared = top.Split('\n').Select(line => WatchPattern.Parse(line, ignoreCase)).OfType<WatchPattern>().ToArray();
                    foreach (var (folder, patterns, entries) in rounds)
                    {
                        WatchPattern[] own = patterns.Split('\n').Select(line => WatchPattern.Parse(line, ignoreCase)).OfType<WatchPattern>().ToArray();
                        var filter = new WatchPathFilter([new WatchPatternSet(repository, shared), new WatchPatternSet(Path.Combine(repository, folder), own)], []);
                        foreach (var (path, directory) in entries)
                            Require(!filter.IsWatched(Path.Combine([repository, .. path.Split('/')]), directory) == ignored.Contains(path),
                                $"Git {(ignored.Contains(path) ? "ignores" : "keeps")} {path}{(directory ? "/" : "")} with case {(ignoreCase ? "ignored" : "kept")} and patterns: {patterns.Replace("\n", " , ")}");
                    }
                }
            }
            finally { DeleteTree(repository); }
            return Task.CompletedTask;
        });
    }

    /// <summary>True when the patterns, read from the base folder, drop the path.</summary>
    private static bool Skipped(string[] patterns, string path, bool directory, bool ignoreCase)
    {
        WatchPattern[] parsed = patterns.Select(line => WatchPattern.Parse(line, ignoreCase)).OfType<WatchPattern>().ToArray();
        return !new WatchPathFilter([new WatchPatternSet(Root, parsed)], []).IsWatched(Path.Combine([Root, .. path.Split('/')]), directory);
    }

    /// <summary>Returns the code and detail an action is refused with.</summary>
    private static string Refused(Action action)
    {
        try { action(); }
        catch (InvalidOperationException error) { return error.Message; }
        return "<accepted>";
    }

    /// <summary>Runs Git in the repository of the case, away from the user's and the system's configuration.</summary>
    /// <param name="repository">Working directory, and the ceiling of repository discovery.</param>
    /// <param name="configuration">Empty file that stands for the user's configuration.</param>
    /// <param name="input">Standard input, or null.</param>
    /// <param name="arguments">Git arguments.</param>
    /// <returns>Standard output. Exit code 1 of check-ignore means that no path is ignored.</returns>
    private static string Git(string repository, string configuration, string? input, params string[] arguments)
    {
        var start = new ProcessStartInfo("git") { WorkingDirectory = repository, UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
            StandardInputEncoding = new UTF8Encoding(false), StandardOutputEncoding = Encoding.UTF8 };
        foreach (string argument in arguments) start.ArgumentList.Add(argument);
        start.Environment["GIT_CONFIG_GLOBAL"] = configuration;
        start.Environment["GIT_CONFIG_NOSYSTEM"] = "1";
        start.Environment["GIT_CEILING_DIRECTORIES"] = Path.GetDirectoryName(repository);
        using Process process = Process.Start(start) ?? throw new InvalidOperationException("Git did not start");
        Task<string> output = process.StandardOutput.ReadToEndAsync(), errors = process.StandardError.ReadToEndAsync();
        if (input is not null) process.StandardInput.Write(input);
        process.StandardInput.Close();
        if (!process.WaitForExit(TimeSpan.FromSeconds(60))) { process.Kill(true); throw new InvalidOperationException("Git did not end within 60 s: " + string.Join(" ", arguments)); }
        if (process.ExitCode is not (0 or 1)) throw new InvalidOperationException($"Git failed with {process.ExitCode}: {errors.GetAwaiter().GetResult().Trim()}");
        return output.GetAwaiter().GetResult();
    }

    /// <summary>Removes a tree that holds read-only Git objects.</summary>
    private static void DeleteTree(string directory)
    {
        foreach (string file in Directory.EnumerateFiles(directory, "*", SearchOption.AllDirectories)) File.SetAttributes(file, FileAttributes.Normal);
        Directory.Delete(directory, true);
    }

    /// <summary>Throws when an independently known invariant fails.</summary>
    private static void Require(bool condition, string message) { if (!condition) throw new InvalidOperationException(message); }
}
