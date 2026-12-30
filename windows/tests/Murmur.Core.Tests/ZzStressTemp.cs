namespace Murmur.Core.Tests;
public class ZzStressTemp
{
    // Random bursts that occupy every pool thread, as other test classes do on a busy runner.
    static async Task<string> Loop(Func<ProviderHttpTests, Task> test, int n, bool busy)
    {
        using var stop = new CancellationTokenSource();
        var noise = new Thread(() =>
        {
            var r = new Random();
            while (busy && !stop.IsCancellationRequested)
            {
                for (var i = 0; i < Environment.ProcessorCount * 3; i++) ThreadPool.UnsafeQueueUserWorkItem(_ => Thread.Sleep(120), null);
                Thread.Sleep(r.Next(50, 400));
            }
        });
        noise.Start(); var burn = Enumerable.Range(0, busy ? 6 : 0).Select(_ => { var b = new Thread(() => { while (!stop.IsCancellationRequested) { } }); b.Start(); return b; }).ToArray();
        var failed = new Dictionary<string, int>();
        for (var i = 0; i < n; i++)
        {
            var t = new ProviderHttpTests();
            try { await test(t); }
            catch (Exception e) { var k = e.Message.Split('\n')[0] + " " + System.Text.RegularExpressions.Regex.Match(e.StackTrace ?? "", @"ProviderHttpTests\.cs:line \d+").Value; failed[k] = failed.GetValueOrDefault(k) + 1; }
            finally { t.Dispose(); }
        }
        stop.Cancel(); noise.Join();
        return $"{failed.Values.Sum()}/{n} failed: " + string.Join("; ", failed.Select(f => $"{f.Value}x {f.Key}"));
    }
    [Theory]
    [InlineData(false, 300)]
    [InlineData(true, 200)]
    public async Task Errors(bool busy, int n) { var s = await Loop(t => t.ProviderErrorsFromTheRealTransport(), n, busy); Console.WriteLine($"STRESS errors busy={busy} {s}"); Assert.StartsWith("0/", s); }
    [Theory]
    [InlineData(false, 300)]
    [InlineData(true, 200)]
    public async Task Cancellation(bool busy, int n) { var s = await Loop(t => t.CancellationCancelsTheRequest(), n, busy); Console.WriteLine($"STRESS cancel busy={busy} {s}"); Assert.StartsWith("0/", s); }
}
