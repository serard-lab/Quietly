using Quietly;

/// <summary>Drives the YAML reader with a scripted stand-in parser, for the shapes the pinned library never produces.</summary>
internal static class ConfigurationYamlReaderCases
{
    /// <summary>Registers the stand-in parser cases.</summary>
    /// <param name="run">Existing assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("the YAML reader codes a parser that ends early, fails without a mark or reports a foreign tag", () =>
        {
            var library = typeof(YamlDotNet.Core.Parser).Assembly;
            Expect(library, "end-early", "ConfigurationStructureLimit", 1, 1);
            Expect(library, "throws", "InvalidYaml", 0, 0);
            Expect(library, "unmarked", "UnexpectedYamlStructure", 0, 0);
            Expect(library, "no-document", "UnexpectedYamlStructure", 2, 1);
            Expect(library, "scalar-root", "UnexpectedYamlStructure", 3, 1);
            Expect(library, "mapping-key", "UnexpectedYamlStructure", 4, 1);
            Expect(library, "after-root", "UnexpectedYamlStructure", 5, 1);
            var parsed = ConfigurationYaml.Parse(library, "foreign-tag");
            if (parsed.Count != 1 || parsed["a"].Value is not long value || value != 1 || parsed["a"].Line != 3 || parsed["a"].Column != 1) throw new InvalidOperationException("A tag without IsEmpty was not ignored");
            return Task.CompletedTask;
        });
    }

    /// <summary>Requires the reader to fail with the code at the coordinates.</summary>
    private static void Expect(System.Reflection.Assembly library, string script, string code, int line, int column)
    {
        try { ConfigurationYaml.Parse(library, script); }
        catch (ConfigurationYamlException error) when (error.Code == code && error.Line == line && error.Column == column) { return; }
        throw new InvalidOperationException($"The {script} parser did not fail with {code} at {line}:{column}");
    }
}

namespace YamlDotNet.Core
{
    using YamlDotNet.Core.Events;

    /// <summary>Stand-in for the pinned parser: plays the event script that its whole input names.</summary>
    internal sealed class Parser
    {
        /// <summary>Events still to play.</summary>
        private readonly Queue<object> events;
        /// <summary>What the next MoveNext does after the events: end, or fail.</summary>
        private readonly bool fails;

        /// <summary>Selects a script by name.</summary>
        /// <param name="input">Name of the script.</param>
        public Parser(TextReader input)
        {
            string script = input.ReadToEnd();
            fails = script == "throws";
            events = new Queue<object>(script switch
            {
                "end-early" => [new StreamStart()],
                "unmarked" => [new Unmarked()],
                "no-document" => [new StreamStart(), new StreamEnd { Start = new(2, 1) }, new MappingStart(), new MappingEnd(), new DocumentEnd(), new StreamEnd()],
                "scalar-root" => [new StreamStart(), new DocumentStart(), new Scalar("a", 3), new MappingEnd(), new DocumentEnd(), new StreamEnd()],
                "mapping-key" => [new StreamStart(), new DocumentStart(), new MappingStart(), new MappingStart { Start = new(4, 1) }, new MappingEnd(), new Scalar("1", 4), new MappingEnd(), new DocumentEnd(), new StreamEnd()],
                "after-root" => [new StreamStart(), new DocumentStart(), new MappingStart(), new MappingEnd(), new Scalar("a", 5), new StreamEnd()],
                "foreign-tag" => [new StreamStart(), new DocumentStart(), new MappingStart(), new Scalar("a", 3), new Scalar("1", 3, new ForeignTag()), new MappingEnd(), new DocumentEnd(), new StreamEnd()],
                _ => [],
            });
        }

        /// <summary>Current event.</summary>
        public object? Current { get; private set; }

        /// <summary>Plays the next event; ends or fails once the script is over.</summary>
        public bool MoveNext()
        {
            if (events.Count == 0)
            {
                if (fails) throw new InvalidOperationException("no mark");
                return false;
            }
            Current = events.Dequeue();
            return true;
        }
    }
}

namespace YamlDotNet.Core.Events
{
    /// <summary>Position of an event.</summary>
    internal sealed class Mark(int line, int column)
    {
        /// <summary>One-based line.</summary>
        public int Line { get; } = line;
        /// <summary>One-based column.</summary>
        public int Column { get; } = column;
    }

    /// <summary>A tag of a type without IsEmpty, which the reader cannot judge and ignores.</summary>
    internal sealed class ForeignTag;

    /// <summary>Base of the marked events.</summary>
    internal abstract class Marked
    {
        /// <summary>Start of the event.</summary>
        public Mark Start { get; init; } = new(1, 1);
    }

    /// <summary>Stream start.</summary>
    internal sealed class StreamStart : Marked;
    /// <summary>Document start.</summary>
    internal sealed class DocumentStart : Marked;
    /// <summary>Mapping start.</summary>
    internal sealed class MappingStart : Marked;
    /// <summary>Mapping end.</summary>
    internal sealed class MappingEnd : Marked;
    /// <summary>Document end.</summary>
    internal sealed class DocumentEnd : Marked;
    /// <summary>Stream end.</summary>
    internal sealed class StreamEnd : Marked;
    /// <summary>An event without a Start mark.</summary>
    internal sealed class Unmarked;

    /// <summary>A plain scalar, optionally tagged.</summary>
    internal sealed class Scalar : Marked
    {
        /// <summary>Creates a scalar on a line.</summary>
        public Scalar(string value, int line, object? tag = null) { Value = value; Tag = tag; Start = new(line, 1); }
        /// <summary>Text of the scalar.</summary>
        public string Value { get; }
        /// <summary>Always plain.</summary>
        public string Style => "Plain";
        /// <summary>Tag, of a foreign type when set.</summary>
        public object? Tag { get; }
    }
}
