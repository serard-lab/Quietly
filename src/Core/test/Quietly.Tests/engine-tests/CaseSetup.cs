using System.Collections;
using Quietly;

/// <summary>Setup shared by a group of cases, run inside the first of them that runs.</summary>
/// <remarks>
/// Listing the cases registers them without running any. A setup outside the cases would run then as well, and Stryker.NET
/// runs every case against each mutant reached outside a case, about a minute per mutant.
/// </remarks>
/// <param name="prepare">Setup of the group; a failure fails the case that ran it, and the next case tries again.</param>
internal sealed class CaseSetup(Action prepare)
{
    /// <summary>True once the setup succeeded, so there is something to restore.</summary>
    internal bool Done { get; private set; }

    /// <summary>Values of the session configuration, which the first read loads: read them inside a case only.</summary>
    internal static IDictionary Settings => ConfigurationService.Snapshot(Directory.GetCurrentDirectory()).Values;

    /// <summary>Returns a runner whose cases prepare the group first, once.</summary>
    /// <param name="run">Existing companion assertion runner.</param>
    internal Func<string, Func<Task>, Task> Wrap(Func<string, Func<Task>, Task> run) => (name, assertion) => run(name, () =>
    {
        if (!Done) { prepare(); Done = true; }
        return assertion();
    });
}
