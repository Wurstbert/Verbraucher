using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging;

namespace Verbraucher.Services;

/// <summary>
/// Verarbeitet QR-Scans unabhängig vom Blazor-Circuit.
/// Auf Mobilgeräten wird der Circuit beim Ausschalten des Bildschirms getrennt
/// und nach einigen Minuten verworfen. Ein laufender Download/Parse in der
/// Seitenkomponente ginge dabei verloren bzw. die Navigation käme nie beim
/// Client an. Deshalb läuft die Verarbeitung hier als Singleton weiter und
/// das Ergebnis wird beim nächsten Laden der Scan-Seite abgeholt.
/// </summary>
public sealed class InvoiceScanService
{
    private static readonly TimeSpan PendingLifetime = TimeSpan.FromMinutes(30);

    private readonly IServiceScopeFactory scopeFactory;
    private readonly ILogger<InvoiceScanService> logger;
    private readonly object gate = new();

    private Task<Guid?>? currentScan;
    private Guid? pendingInvoiceId;
    private DateTime pendingSince;

    private static readonly HttpClient Http = CreateClient();

    public InvoiceScanService(IServiceScopeFactory scopeFactory, ILogger<InvoiceScanService> logger)
    {
        this.scopeFactory = scopeFactory;
        this.logger = logger;
    }

    public sealed record ScanStatus(Guid? PendingInvoiceId, Task<Guid?>? RunningScan);

    /// <summary>
    /// Liefert den aktuellen Zustand ohne einen neuen Scan zu starten.
    /// Wird beim Laden/Neuladen der Scan-Seite aufgerufen.
    /// </summary>
    public ScanStatus GetStatus()
    {
        lock (gate)
        {
            ExpirePendingLocked();
            var running = currentScan is { IsCompleted: false } ? currentScan : null;
            return new ScanStatus(pendingInvoiceId, running);
        }
    }

    /// <summary>
    /// Startet die Verarbeitung eines Codes. Läuft bereits ein Scan, wird
    /// derselbe Task zurückgegeben. Mehrfach-Callbacks des Scanners führen
    /// dadurch nicht zu parallelen Downloads/Parses derselben Dateien.
    /// </summary>
    public Task<Guid?> StartScan(string code)
    {
        lock (gate)
        {
            if (currentScan is { IsCompleted: false })
            {
                return currentScan;
            }

            pendingInvoiceId = null;
            pendingSince = default;
            currentScan = Task.Run(() => ProcessAsync(code));
            return currentScan;
        }
    }

    /// <summary>
    /// Bestätigt, dass die Rechnungsübersicht im Browser tatsächlich
    /// angezeigt wurde. invoiceId == null bestätigt die allgemeine Übersicht.
    /// </summary>
    public void Acknowledge(Guid? invoiceId)
    {
        lock (gate)
        {
            if (invoiceId is null || pendingInvoiceId == invoiceId)
            {
                pendingInvoiceId = null;
                pendingSince = default;
            }
        }
    }

    private void ExpirePendingLocked()
    {
        if (pendingInvoiceId is not null && DateTime.UtcNow - pendingSince > PendingLifetime)
        {
            pendingInvoiceId = null;
            pendingSince = default;
        }
    }

    private async Task<Guid?> ProcessAsync(string code)
    {
        string? fileNamePdf = null;

        try
        {
            string name = code.Split('/').Last();
            if (string.IsNullOrWhiteSpace(name) || !Guid.TryParse(name, out _))
            {
                throw new InvalidOperationException($"QR-Code enthält keine gültige Rechnungs-ID: {code}");
            }

            string dir = "/home/wursti/Public/RawInvoices";
            Directory.CreateDirectory(dir);

            fileNamePdf = Path.Combine(dir, name + ".pdf");
            string fileNameHtml = Path.Combine(dir, name + ".html");

            logger.LogInformation("Scan {Code} -> {File}", code, fileNamePdf);

            if (!File.Exists(fileNamePdf))
            {
                // Aufruf der Landeseite vortäuschen, um PDF-Erstellung anzustoßen
                for (int i = 1; i <= 5; i++)
                {
                    await DownloadToFileAsync(code, fileNameHtml);
                    await Task.Delay(i * 2000);
                }

                await DownloadToFileAsync(code.Replace("id", "pdf"), fileNamePdf);
            }

            Guid? invoiceId;
            using (var scope = scopeFactory.CreateScope())
            {
                var pdfService = scope.ServiceProvider.GetRequiredService<PdfService>();

                // Parse ist CPU-gebunden und synchron
                invoiceId = await Task.Run(() => pdfService.Parse(fileNamePdf));
            }

            if (invoiceId is null)
            {
                throw new InvalidOperationException($"Rechnung {name} konnte nicht gelesen werden.");
            }

            lock (gate)
            {
                pendingInvoiceId = invoiceId;
                pendingSince = DateTime.UtcNow;
            }

            logger.LogInformation("Scan {Code} abgeschlossen -> Rechnung {InvoiceId}", code, invoiceId);
            return invoiceId;
        }
        catch (Exception ex)
        {
            logger.LogError(ex, "Scan von {Code} fehlgeschlagen", code);

            // Halbfertiges/fehlerhaftes PDF nicht liegen lassen - sonst würde
            // der nächste Scan es fälschlich als fertig betrachten.
            if (fileNamePdf is not null)
            {
                try { File.Delete(fileNamePdf); } catch { /* egal */ }
            }

            return null;
        }
    }

    private static HttpClient CreateClient()
    {
        var client = new HttpClient();
        var h = client.DefaultRequestHeaders;
        h.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:133.0) Gecko/20100101 Firefox/133.0");
        h.Accept.ParseAdd("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8");
        h.AcceptLanguage.ParseAdd("de,en-US;q=0.7,en;q=0.3");
        h.Add("Sec-Fetch-User", "?1");
        h.Add("Sec-Fetch-Dest", "document");
        h.Add("Sec-Fetch-Mode", "navigate");
        h.Add("Sec-Fetch-Site", "none");
        return client;
    }

    private static async Task DownloadToFileAsync(string url, string path)
    {
        // Erst in eine temporäre Datei schreiben und dann atomar umbenennen,
        // damit bei Abbruch (z.B. App-Neustart) keine halbe PDF liegen bleibt.
        string tempPath = path + ".tmp";

        try
        {
            using var response = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead);
            response.EnsureSuccessStatusCode();

            await using (var stream = await response.Content.ReadAsStreamAsync())
            {
                await using (var file = new FileStream(tempPath, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true))
                {
                    await stream.CopyToAsync(file);
                }
            }

            File.Move(tempPath, path, overwrite: true);
        }
        catch
        {
            try { File.Delete(tempPath); } catch { /* egal */ }
            throw;
        }
    }
}
