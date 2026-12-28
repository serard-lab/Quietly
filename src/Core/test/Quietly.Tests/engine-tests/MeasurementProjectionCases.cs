using System.Text.Json;
using Quietly;

/// <summary>Read projection of stored measurement rows, against literal JSON written by hand.</summary>
internal static class MeasurementProjectionCases
{
    /// <summary>Registers the cases; none touches a database.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal static async Task RunAsync(Func<string, Func<Task>, Task> run)
    {
        await run("measurement projection keeps declared metadata of the declared kind and replaces unsafe diagnostic codes", () =>
        {
            string wide = new('A', 64), wider = new('A', 65);
            string payload = """
                {"InvocationId":"i","Data":{"secret":1},"Message":"boom","Command":{"x":1},"Execution":"scalar",
                 "Error":[{"Code":"WIDE","Phase":"WIDER"},{"Code":"a b","Phase":"é"},{"Code":{"x":1},"Phase":null},{"Code":"_","Phase":"-"},
                          {"Code":".","Phase":"Z9"},{"Code":"a/b","Phase":5,"Message":"m"},null,"text"],
                 "Sources":null,"OutputBytes":{"x":1},"Truncated":true,"CallbackMs":[1],
                 "Completeness":{"Unknown":1}}
                """.Replace("WIDER", wider).Replace("WIDE", wide);
            string expected = """
                {"InvocationId":"i","Command":null,"Execution":null,
                 "Error":[{"Code":"WIDE","Phase":"LegacyDiagnostic"},{"Code":"LegacyDiagnostic","Phase":"LegacyDiagnostic"},{"Code":"LegacyDiagnostic","Phase":null},
                          {"Code":"_","Phase":"-"},{"Code":".","Phase":"Z9"},{"Code":"LegacyDiagnostic","Phase":"LegacyDiagnostic"},null,null],
                 "Completeness":{},"Sources":null,"OutputBytes":null,"Truncated":true,"CallbackMs":null}
                """.Replace("WIDE", wide);
            Same(expected, MeasurementProjection.Read(payload).GetRawText());

            // A single object where an array is declared becomes a one-item array; a string Error of a native measurement is a code too.
            Same("""{"InvocationId":"j","Execution":{"Native":{"ExitCode":3,"Error":"LegacyDiagnostic"}},"Error":[{"Code":"Disk.Full"}]}""",
                MeasurementProjection.Read("""{"InvocationId":"j","Execution":{"Native":{"ExitCode":3,"Error":"Disk/full"}},"Error":{"Code":"Disk.Full"}}""").GetRawText());
            return Task.CompletedTask;
        });

        await run("measurement projection reads 64 levels of JSON and refuses a 65th", () =>
        {
            static string Nested(int depth) => """{"InvocationId":"k","Data":""" + new string('[', depth - 1) + new string(']', depth - 1) + "}";
            Same("""{"InvocationId":"k"}""", MeasurementProjection.Read(Nested(64)).GetRawText());
            try { MeasurementProjection.Read(Nested(65)); }
            catch (JsonException) { return Task.CompletedTask; }
            throw new InvalidOperationException("A 65-level payload was read");
        });
    }

    /// <summary>Compares two JSON texts once the white space of the expectation is removed.</summary>
    /// <param name="expected">Expected JSON, laid out for reading; it holds no white space inside strings.</param>
    /// <param name="actual">Compact projected JSON.</param>
    private static void Same(string expected, string actual)
    {
        string compact = string.Concat(expected.Where(c => !char.IsWhiteSpace(c)));
        if (compact != actual) throw new InvalidOperationException("Projection mismatch: " + actual);
    }
}
