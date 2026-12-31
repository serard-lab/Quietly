using System.Collections;
using System.Collections.Specialized;
using System.Globalization;
using System.Management.Automation;
using Quietly;

/// <summary>Bounded delivery projection and member access, against literal renderings written by hand.</summary>
internal static class QuietProjectionCases
{
    /// <summary>Registers the cases; none starts a runspace.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("delivery projection bounds strings at their exact length and never splits a surrogate pair", () =>
        {
            Expect(null, null, 5, 3, "null", 0, false, 0);
            Expect("abc", null, 5, 3, "\"abc\"", 0, false, 1);
            Expect("abcd", null, 5, 3, "\"abc…\"", 1, false, 1);
            Expect("a\U0001F600", null, 5, 2, "\"a…\"", 1, false, 1);
            Expect("\U0001F600", null, 5, 1, "\"…\"", 1, false, 1);
            Expect("x", null, 5, 0, "\"…\"", 1, false, 1);
            Expect(new PSObject("hello"), null, 5, 10, "\"hello\"", 0, false, 1);
            Expect(42, null, 5, 10, "42", 0, false, 1);
            return Task.CompletedTask;
        });

        await run("delivery projection counts every omission of a container and marks the uncountable ones", () =>
        {
            var custom = new PSObject();
            custom.Properties.Add(new PSNoteProperty("a", 1));
            custom.Properties.Add(new PSNoteProperty("b", "x"));
            Expect(custom, null, 5, 10, "{a:1,b:\"x\"}", 0, false, 3);
            var map = new OrderedDictionary { [new NullName()] = 1, ["k"] = "v", ["z"] = 3 };
            Expect(map, null, 2, 10, "{:1,k:\"v\"}", 1, false, 3);
            Expect(new List<int> { 0, 1, 2, 3, 4 }, null, 2, 10, "[0,1]", 3, false, 3);
            Expect(Numbers(5), null, 2, 10, "[0,1]", 1, true, 3);
            Expect(new Four(), null, 2, 10, "{A:1,B:2}", 2, false, 3);
            Expect(new object[] { new object[] { 1 } }, 2, 5, 5, "[[\"[StructureLimit]\"]]", 1, true, 3);
            Expect(new object[] { 1 }, 0, 5, 5, "\"[StructureLimit]\"", 1, true, 1);
            // Maps and property bags spend one level per nesting, as lists do.
            Expect(new OrderedDictionary { ["a"] = new OrderedDictionary { ["b"] = 1 } }, 2, 5, 5, "{a:{b:\"[StructureLimit]\"}}", 1, true, 3);
            var inner = new PSObject();
            inner.Properties.Add(new PSNoteProperty("b", 1));
            var outer = new PSObject();
            outer.Properties.Add(new PSNoteProperty("a", inner));
            Expect(outer, 2, 5, 5, "{a:{b:\"[StructureLimit]\"}}", 1, true, 3);
            return Task.CompletedTask;
        });

        await run("delivery projection stops at 512 nodes in one delivery", () =>
        {
            var state = new ProjectionState();
            var copy = (object?[])QuietProjection.Project(Enumerable.Range(0, 600).ToList(), state, 1000, 10)!;
            if (copy.Length != 600 || (int)copy[510]! != 510 || (string)copy[511]! != "[StructureLimit]" || (string)copy[599]! != "[StructureLimit]")
                throw new InvalidOperationException("The node bound moved: " + Render(copy[510]) + " " + Render(copy[511]));
            if (state.Omitted != 89 || !state.UnknownOmissions || state.Nodes != 601) throw new InvalidOperationException($"Counters {state.Omitted} {state.UnknownOmissions} {state.Nodes}");
            return Task.CompletedTask;
        });

        await run("delivery projection without a budget visits every node and still stops at its depth", () =>
        {
            if (new ProjectionState().Unbounded) throw new InvalidOperationException("A delivery has no budget by default");
            var state = new ProjectionState { Unbounded = true };
            var copy = (object?[])QuietProjection.Project(Enumerable.Range(0, 600).ToList(), state, int.MaxValue, int.MaxValue)!;
            if (copy.Length != 600 || (int)copy[511]! != 511 || (int)copy[599]! != 599) throw new InvalidOperationException("A node was cut without a budget: " + Render(copy[511]) + " " + Render(copy[599]));
            if (state.Omitted != 0 || state.UnknownOmissions || state.Nodes != 601) throw new InvalidOperationException($"Counters {state.Omitted} {state.UnknownOmissions} {state.Nodes}");
            // The depth guards a structure that holds itself: lifting the budgets does not lift it.
            var deep = new ProjectionState { Unbounded = true };
            string nested = Render(QuietProjection.Project(new object[] { new object[] { 1 } }, deep, int.MaxValue, int.MaxValue, 2));
            if (nested != "[[\"[StructureLimit]\"]]" || deep.Omitted != 1 || !deep.UnknownOmissions) throw new InvalidOperationException("The depth was lifted with the budgets: " + nested);
            return Task.CompletedTask;
        });

        await run("members read dictionaries, wrapped and custom objects alike and replace a note in place", () =>
        {
            var custom = new PSObject();
            custom.Properties.Add(new PSNoteProperty("a", 2));
            var table = new Hashtable { ["a"] = 1 };
            object?[] actual =
            [
                Members.Get(null, "a"), Members.Get(new PSObject(table), "a"), Members.Get(table, "b"),
                Members.Get(custom, "a"), Members.Get(custom, "zz"), Members.Get(new Four(), "C"), Members.Get(new PSObject(new Four()), "D"),
                Members.Get(new Dictionary<string, object> { ["a"] = 5 }, "a"), Members.Get(new Dictionary<string, object> { ["a"] = 5 }, "b"), Members.Get(new OrderedDictionary { ["a"] = 6 }, "b"),
            ];
            if (Render(actual) != "[null,1,null,2,null,3,4,5,null,null]") throw new InvalidOperationException("Members: " + Render(actual));
            var bag = new PSObject();
            Members.SetNote(bag, "n", 1);
            Members.SetNote(bag, "n", 2);
            if (bag.Properties.Count(property => property.Name == "n") != 1 || (int)Members.Get(bag, "n")! != 2) throw new InvalidOperationException("SetNote added a duplicate");
            return Task.CompletedTask;
        });
    }

    /// <summary>Projects one value with fresh counters and compares the rendering and every counter.</summary>
    private static void Expect(object? value, int? depth, int maxItems, int maxCharacters, string rendered, long omitted, bool unknown, int nodes)
    {
        var state = new ProjectionState();
        object? projected = depth is int levels
            ? QuietProjection.Project(value, state, maxItems, maxCharacters, levels)
            : QuietProjection.Project(value, state, maxItems, maxCharacters);
        string actual = Render(projected);
        if (actual != rendered || state.Omitted != omitted || state.UnknownOmissions != unknown || state.Nodes != nodes)
            throw new InvalidOperationException($"Projected {actual} omitted={state.Omitted} unknown={state.UnknownOmissions} nodes={state.Nodes}, expected {rendered} {omitted} {unknown} {nodes}");
    }

    /// <summary>Renders a projection compactly: keys bare, strings quoted.</summary>
    /// <param name="value">Projected value.</param>
    private static string Render(object? value) => value switch
    {
        null => "null",
        string text => "\"" + text + "\"",
        OrderedDictionary map => "{" + string.Join(",", map.Cast<DictionaryEntry>().Select(entry => entry.Key + ":" + Render(entry.Value))) + "}",
        object?[] items => "[" + string.Join(",", items.Select(Render)) + "]",
        _ => Convert.ToString(value, CultureInfo.InvariantCulture) ?? "",
    };

    /// <summary>Sequence that is not a collection, so its length is unknown.</summary>
    /// <param name="count">Items produced.</param>
    private static IEnumerable<int> Numbers(int count)
    {
        for (int item = 0; item < count; item++) yield return item;
    }

    /// <summary>Dictionary key whose text is null.</summary>
    private sealed class NullName
    {
        /// <summary>Returns no text, as a broken key may.</summary>
        public override string? ToString() => null;
    }

    /// <summary>CLR object with four public properties in declaration order.</summary>
    private sealed class Four
    {
        /// <summary>First.</summary>
        public int A => 1;
        /// <summary>Second.</summary>
        public int B => 2;
        /// <summary>Third.</summary>
        public int C => 3;
        /// <summary>Fourth.</summary>
        public int D => 4;
    }
}
