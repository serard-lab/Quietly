using System.Text;
using System.Text.RegularExpressions;

namespace Quietly;

/// <summary>One pattern written as in a .gitignore file, compiled once into an expression that matches in linear time.</summary>
internal sealed class WatchPattern
{
    private WatchPattern(bool negative, bool directoryOnly, bool anchored, Regex expression) =>
        (Negative, DirectoryOnly, Anchored, Expression) = (negative, directoryOnly, anchored, expression);

    /// <summary>True for a pattern that starts with "!": a match takes the path back out of the set.</summary>
    internal bool Negative { get; }

    /// <summary>True for a pattern that ends with "/": it matches a directory only.</summary>
    internal bool DirectoryOnly { get; }

    /// <summary>True when the pattern holds a "/" before its end: it is matched against the path from the base folder, not against a name at any depth.</summary>
    internal bool Anchored { get; }

    /// <summary>Matches the whole relative path of an anchored pattern, or one name otherwise.</summary>
    internal Regex Expression { get; }

    /// <summary>Reads one line.</summary>
    /// <param name="line">Pattern text, without its line ending.</param>
    /// <param name="ignoreCase">True to compare names without case, as a Windows file system does.</param>
    /// <returns>The pattern, or null for a blank line or a comment.</returns>
    /// <exception cref="InvalidOperationException">InvalidWatchPattern for a pattern that can match nothing; UnsupportedWatchPattern for a named character class.</exception>
    internal static WatchPattern? Parse(string line, bool ignoreCase)
    {
        string text = TrimTrailingSpaces(line);
        if (text.Length == 0 || text[0] == '#') return null;
        bool negative = text[0] == '!';
        string body = negative ? text[1..] : text;
        bool directoryOnly = body.EndsWith('/');
        if (directoryOnly) body = body[..^1];
        bool anchored = body.Contains('/');
        if (body.StartsWith('/')) body = body[1..];
        if (body.Length == 0) throw Invalid(line);
        RegexOptions options = RegexOptions.NonBacktracking | RegexOptions.CultureInvariant | RegexOptions.Singleline | (ignoreCase ? RegexOptions.IgnoreCase : RegexOptions.None);
        return new WatchPattern(negative, directoryOnly, anchored, new Regex(Translate(body, anchored, line), options));
    }

    /// <summary>Drops the spaces that end a line, unless a backslash quotes them.</summary>
    private static string TrimTrailingSpaces(string line)
    {
        int end = 0;
        for (int index = 0; index < line.Length; index++)
        {
            bool quoted = line[index] == '\\' && index + 1 < line.Length;
            if (quoted) index++;
            if (quoted || line[index] != ' ') end = index + 1;
        }
        return line[..end];
    }

    /// <summary>Writes the expression of a pattern body.</summary>
    /// <param name="body">Pattern without its "!" and without its first and last "/".</param>
    /// <param name="pathname">True when "**" between separators spans folders.</param>
    /// <param name="line">Original text, for the error.</param>
    private static string Translate(string body, bool pathname, string line)
    {
        var expression = new StringBuilder("\\A");
        int index = 0;
        while (index < body.Length)
        {
            char character = body[index];
            if (character == '\\')
            {
                if (index + 1 == body.Length) throw Invalid(line);
                expression.Append(Regex.Escape(body[index + 1].ToString()));
                index += 2;
            }
            else if (character == '*')
            {
                int after = index;
                while (after < body.Length && body[after] == '*') after++;
                bool folders = pathname && after - index >= 2 && (index == 0 || body[index - 1] == '/') && (after == body.Length || body[after] == '/');
                if (!folders) expression.Append("[^/]*");
                else if (after == body.Length) expression.Append(".*");
                else { expression.Append("(?:.*/)?"); after++; }
                index = after;
            }
            else if (character == '?') { expression.Append("[^/]"); index++; }
            else if (character == '[') index = AppendClass(body, index, expression, line);
            else { expression.Append(Regex.Escape(character.ToString())); index++; }
        }
        return expression.Append("\\z").ToString();
    }

    /// <summary>Writes one bracket expression; it never matches a separator.</summary>
    /// <param name="body">Pattern body.</param>
    /// <param name="open">Position of the opening bracket.</param>
    /// <param name="expression">Receives the character class.</param>
    /// <param name="line">Original text, for the error.</param>
    /// <returns>Position after the closing bracket.</returns>
    private static int AppendClass(string body, int open, StringBuilder expression, string line)
    {
        int index = open + 1;
        bool negated = index < body.Length && body[index] is '!' or '^';
        if (negated) index++;
        var items = new StringBuilder();
        // A closing bracket placed first is a member, not the end.
        for (bool first = true; ; first = false)
        {
            if (index >= body.Length) throw Invalid(line);
            if (body[index] == ']' && !first) break;
            if (body[index] == '[' && index + 1 < body.Length && body[index + 1] == ':') throw new InvalidOperationException("UnsupportedWatchPattern: " + line);
            char low = Member(body, ref index, line), high = low;
            if (index + 1 < body.Length && body[index] == '-' && body[index + 1] != ']')
            {
                index++;
                high = Member(body, ref index, line);
            }
            // A range written backwards holds no character.
            if (low <= high) items.Append(ClassText(low)).Append('-').Append(ClassText(high));
        }
        if (negated) expression.Append("[^").Append(items).Append("/]");
        else if (items.Length == 0) expression.Append("[^\\s\\S]");
        else expression.Append('[').Append(items).Append("-[/]]");
        return index + 1;
    }

    /// <summary>Reads one member of a bracket expression, after its backslash when it has one.</summary>
    private static char Member(string body, ref int index, string line)
    {
        if (body[index] == '\\') index++;
        if (index >= body.Length) throw Invalid(line);
        return body[index++];
    }

    /// <summary>Writes a character so that a character class reads it literally.</summary>
    private static string ClassText(char character) => character is '\\' or ']' or '[' or '^' or '-' ? "\\" + character : character.ToString();

    private static InvalidOperationException Invalid(string line) => new("InvalidWatchPattern: " + line);
}

/// <summary>The ordered patterns of one source and the folder their paths are relative to.</summary>
/// <param name="baseDirectory">Full path of a watched root for inline patterns, or of the folder of a pattern file.</param>
/// <param name="patterns">Patterns in the order written; the last one that matches decides.</param>
internal sealed class WatchPatternSet(string baseDirectory, IReadOnlyList<WatchPattern> patterns)
{
    /// <summary>Writes a path relative to the base with "/" separators and locates the end of each of its segments.</summary>
    /// <param name="fullPath">Full path of a file or directory.</param>
    /// <returns>Null for the base itself and for a path outside it.</returns>
    internal (string Text, int[] Ends)? Relative(string fullPath)
    {
        string relative = Path.GetRelativePath(baseDirectory, fullPath);
        if (relative == "." || relative == ".." || relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal) || Path.IsPathRooted(relative)) return null;
        // The platform separator only: on Linux a backslash is a legal character of a name.
        string text = relative.Replace(Path.DirectorySeparatorChar, '/');
        var ends = new List<int>();
        for (int index = 0; index < text.Length; index++) if (text[index] == '/') ends.Add(index);
        ends.Add(text.Length);
        return (text, ends.ToArray());
    }

    /// <summary>Finds the last pattern that matches the first segments of a relative path.</summary>
    /// <param name="text">Relative path with "/" separators.</param>
    /// <param name="ends">End of each segment.</param>
    /// <param name="level">Number of leading segments that form the candidate.</param>
    /// <param name="directory">True when the candidate is a directory.</param>
    /// <returns>True for a match, false for a negated match, null when no pattern matches.</returns>
    internal bool? Last(string text, int[] ends, int level, bool directory)
    {
        int end = ends[level - 1];
        int start = level == 1 ? 0 : ends[level - 2] + 1;
        for (int index = patterns.Count - 1; index >= 0; index--)
        {
            WatchPattern pattern = patterns[index];
            if (pattern.DirectoryOnly && !directory) continue;
            if (pattern.Expression.IsMatch(pattern.Anchored ? text.AsSpan(0, end) : text.AsSpan(start, end - start))) return !pattern.Negative;
        }
        return null;
    }
}

/// <summary>Decides which changed paths a Watch keeps, from its skip and only patterns. Immutable, so watcher threads share it.</summary>
/// <param name="skip">Sources of patterns whose paths are dropped; a later source wins over an earlier one.</param>
/// <param name="only">Sources of patterns a path must match to be kept; none keeps every path.</param>
internal sealed class WatchPathFilter(IReadOnlyList<WatchPatternSet> skip, IReadOnlyList<WatchPatternSet> only)
{
    /// <summary>Largest pattern file read.</summary>
    internal const int MaximumFileBytes = 1024 * 1024;

    /// <summary>Builds the filter of one Watch.</summary>
    /// <param name="bases">Folder of each watched root; inline patterns are relative to each of them.</param>
    /// <param name="skip">Inline skip patterns.</param>
    /// <param name="skipFiles">Full paths of skip pattern files; their patterns are relative to the folder of the file.</param>
    /// <param name="only">Inline only patterns.</param>
    /// <param name="onlyFiles">Full paths of only pattern files.</param>
    /// <param name="ignoreCase">True to compare names without case.</param>
    internal static WatchPathFilter Create(IReadOnlyList<string> bases, string[] skip, string[] skipFiles, string[] only, string[] onlyFiles, bool ignoreCase) =>
        new(Sets(bases, skipFiles, skip, ignoreCase), Sets(bases, onlyFiles, only, ignoreCase));

    /// <summary>True when a change of this path belongs to the Watch.</summary>
    /// <param name="fullPath">Full path of the changed file or directory.</param>
    /// <param name="isDirectory">True when the path is known to be a directory; a deleted path is not.</param>
    internal bool IsWatched(string fullPath, bool isDirectory) =>
        (only.Count == 0 || Matches(only, fullPath, isDirectory)) && !Matches(skip, fullPath, isDirectory);

    /// <summary>Reads the patterns of a file written like a .gitignore.</summary>
    /// <param name="path">Full path of the file.</param>
    /// <param name="ignoreCase">True to compare names without case.</param>
    /// <exception cref="InvalidOperationException">WatchPatternFileNotFound, WatchPatternFileTooLarge, WatchPatternFileInvalid, or the code of an invalid pattern.</exception>
    internal static WatchPattern[] ReadFile(string path, bool ignoreCase)
    {
        byte[] bytes;
        try
        {
            using FileStream stream = File.OpenRead(path);
            if (stream.Length > MaximumFileBytes) throw new InvalidOperationException("WatchPatternFileTooLarge: " + path);
            bytes = new byte[stream.Length];
            stream.ReadExactly(bytes);
        }
        catch (Exception error) when (error is FileNotFoundException or DirectoryNotFoundException) { throw new InvalidOperationException("WatchPatternFileNotFound: " + path); }
        string text;
        try { text = StrictUtf8.Instance.GetString(bytes); }
        catch (DecoderFallbackException) { throw new InvalidOperationException("WatchPatternFileInvalid: " + path); }
        if (text.StartsWith('\uFEFF')) text = text[1..];
        var patterns = new List<WatchPattern>();
        foreach (string line in text.Split('\n'))
            if (WatchPattern.Parse(line.EndsWith('\r') ? line[..^1] : line, ignoreCase) is { } pattern) patterns.Add(pattern);
        return patterns.ToArray();
    }

    /// <summary>Orders the sources of one option pair: the files as given, then the inline patterns once per base.</summary>
    private static WatchPatternSet[] Sets(IReadOnlyList<string> bases, string[] files, string[] inline, bool ignoreCase)
    {
        var sets = new List<WatchPatternSet>();
        // A pattern file is named by its full path, so it has a folder.
        foreach (string file in files) sets.Add(new WatchPatternSet(Path.GetDirectoryName(file)!, ReadFile(file, ignoreCase)));
        if (inline.Length == 0) return sets.ToArray();
        WatchPattern[] patterns = inline.Select(text => WatchPattern.Parse(text, ignoreCase) ?? throw new InvalidOperationException("InvalidWatchPattern: " + text)).ToArray();
        foreach (string directory in bases) sets.Add(new WatchPatternSet(directory, patterns));
        return sets.ToArray();
    }

    /// <summary>
    /// Applies the sources as Git applies its ignore files: each folder that leads to the path is judged first, from the
    /// top, and a matched folder covers everything under it; at each level the last pattern that matches decides.
    /// </summary>
    private static bool Matches(IReadOnlyList<WatchPatternSet> sets, string fullPath, bool isDirectory)
    {
        var relatives = new (string Text, int[] Ends)?[sets.Count];
        int deepest = 0;
        for (int index = 0; index < sets.Count; index++)
        {
            relatives[index] = sets[index].Relative(fullPath);
            if (relatives[index] is { } inside) deepest = Math.Max(deepest, inside.Ends.Length);
        }
        // "above" counts the folders between the candidate and the path: zero is the path itself.
        for (int above = deepest; above-- > 0;)
        {
            bool? verdict = null;
            for (int index = sets.Count - 1; index >= 0 && verdict is null; index--)
            {
                // No pattern variable here: a mutant that leaves it unassigned makes Stryker drop every mutant of the method.
                (string Text, int[] Ends)? relative = relatives[index];
                if (relative is null || relative.Value.Ends.Length <= above) continue;
                verdict = sets[index].Last(relative.Value.Text, relative.Value.Ends, relative.Value.Ends.Length - above, above > 0 || isDirectory);
            }
            if (verdict == true) return true;
        }
        return false;
    }
}
