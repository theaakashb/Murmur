using System.Diagnostics;
namespace Murmur.Core.Tests;
public class ZzStressTemp
{
    /// Runs the test in parallel lanes. "busy": the pool is capped and random bursts take all of it for about 0.36 s, so timers and replies run late.
    static async Task Loop(string name, Func<ProviderHttpTests, Task> test, bool busy, int lanes, int each)
    {
        ThreadPool.GetMaxThreads(out var max, out var io);
        var cores = Environment.ProcessorCount;
        ThreadPool.GetMinThreads(out var min, out var minIo);
        // The test host raises the minimum, and a maximum below it is refused.
        if (busy) Assert.True(ThreadPool.SetMinThreads(cores, minIo) && ThreadPool.SetMaxThreads(cores, io), $"pool not capped: min {min}");
        using var stop = new CancellationTokenSource();
        var late = 0.0;
        var noise = new Thread(() =>
        {
            var r = new Random();
            while (busy && !stop.IsCancellationRequested)
            {
                using var left = new CountdownEvent(cores * 3);
                for (var i = 0; i < cores * 3; i++) ThreadPool.UnsafeQueueUserWorkItem(_ => { Thread.Sleep(120); left.Signal(); }, null);
                left.Wait();
                Thread.Sleep(r.Next(20, 200));
            }
        });
        noise.Start();
        var probe = Task.Run(async () => { while (!stop.IsCancellationRequested) { var w = Stopwatch.StartNew(); await Task.Delay(50); late = Math.Max(late, w.Elapsed.TotalMilliseconds - 50); } });
        var failed = new System.Collections.Concurrent.ConcurrentDictionary<string, int>();
        var clock = Stopwatch.StartNew();
        await Task.WhenAll(Enumerable.Range(0, lanes).Select(_ => Task.Run(async () =>
        {
            for (var i = 0; i < each; i++)
            {
                var t = new ProviderHttpTests();
                try { await test(t); }
                catch (Exception e)
                {
                    var at = System.Text.RegularExpressions.Regex.Match(e.StackTrace ?? "", @"ProviderHttpTests\.cs:line \d+").Value;
                    failed.AddOrUpdate(e.Message.Split('\n')[0].Trim() + " " + at, 1, (_, n) => n + 1);
                }
                finally { t.Dispose(); }
            }
        })));
        var took = clock.Elapsed.TotalSeconds;
        stop.Cancel(); noise.Join(); await probe;
        ThreadPool.SetMaxThreads(max, io); ThreadPool.SetMinThreads(min, minIo);
        Console.WriteLine($"STRESS {name} busy={busy} pool min was {min} on {cores} cores, failed {failed.Values.Sum()} of {lanes * each} in {took:0} s, a 50 ms timer up to {late:0} ms late: {string.Join("; ", failed.Select(f => $"{f.Value}x {f.Key}"))}");
        Assert.Empty(failed);
    }
    [Theory, InlineData(false), InlineData(true)]
    public Task Errors(bool busy) => Loop("errors", t => t.ProviderErrorsFromTheRealTransport(), busy, 10, 25);
    [Theory, InlineData(false), InlineData(true)]
    public Task Cancellation(bool busy) => Loop("cancel", t => t.CancellationCancelsTheRequest(), busy, 10, 25);
}
