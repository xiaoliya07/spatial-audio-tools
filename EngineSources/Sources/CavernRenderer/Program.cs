using Cavern.CavernSettings;
using Cavern.Channels;
using Cavern.Format.Common;
using Cavern.Format.Environment;
using Cavern.Format.Renderers;
using Cavern.Format;
using Cavernize.Logic.CavernSettings;
using Cavernize.Logic.Models;
using Cavernize.Logic.Models.RenderTargets;
using Cavernize.Logic.Rendering;

namespace CavernRenderer;

sealed class RendererApp : ICavernizeApp
{
    public bool Rendering { get; private set; }
    public AudioFile LoadedFile { get; private set; }
    public CavernizeTrack SelectedTrack { get; set; }
    public ExportFormat ExportFormat { get; set; } = new(Codec.ADM_BWF, string.Empty, 128, "ADM BWF");
    public RenderTarget RenderTarget { get; set; } = RenderTarget.Targets.First(x => x.Name == "7.1.4");
    public UpmixingSettings UpmixingSettings { get; } = new(false);
    public RenderingSettings RenderingSettings { get; } = new();
    readonly ConversionEnvironment environment;
    bool sparseJocWarningReported;

    void ReportSparseJocWarning()
    {
        if (sparseJocWarningReported || SelectedTrack?.Renderer is not EnhancedAC3Renderer renderer || !renderer.WorkedAround)
            return;
        sparseJocWarningReported = true;
        Console.Error.WriteLine("[WARN] This file had some parts which were coded in sparse JOC. This part of the E-AC-3 standard is not correctly documented, thus can't be decoded, and was muted. Small distortions in the audio are expected.");
    }

    public RendererApp() => environment = new ConversionEnvironment(this);
    public void OpenContent(string path) => OpenContent(new AudioFile(path));
    public void OpenContent(AudioFile file)
    {
        LoadedFile?.Dispose();
        LoadedFile = file;
        if (file.Tracks.Count == 0) throw new InvalidDataException("No supported audio tracks were found.");
        SelectedTrack = file.Tracks[0];
    }
    public void Reset() { LoadedFile?.Dispose(); LoadedFile = null; SelectedTrack = null; }
    public void RenderContent(string path) => GetRenderTask(path)();

    public Action GetRenderTask(string path)
    {
        if (SelectedTrack == null || !SelectedTrack.Supported) throw new InvalidOperationException("The selected track is not supported by Cavern.");
        if (string.IsNullOrWhiteSpace(path)) throw new ArgumentException("An output path is required.");
        sparseJocWarningReported = false;
        environment.AttachToListener(SelectedTrack);
        ReportSparseJocWarning();
        Codec codec = ExportFormat.Codec;
        BitDepth bits = BitDepth.Int24;
        if (codec == Codec.PCM_LE)
        {
            // Keep the requested channel order. WAVE masks only describe channels in canonical bit order.
            RenderingSettings.WAVChannelSkip = !HasStandardWaveMask(RenderTarget.Channels);
            AudioWriter pcmWriter = CavernizeOutput.CreateRenderOutput(this, path, environment, SelectedTrack, codec, BitDepth.Int24);
            return () => RenderToSpeakers(pcmWriter);
        }
        EnvironmentWriter writer = EnvironmentWriter.Create(path, codec, environment.Listener, SelectedTrack.Length, bits, SelectedTrack.Renderer);
        if (writer is DolbyAtmosBWFWriter atmosWriter) atmosWriter.ExtendWithMuteTarget();
        return () =>
        {
            Rendering = true;
            try
            {
                long frames = (SelectedTrack.Length + environment.Listener.UpdateRate - 1) / environment.Listener.UpdateRate;
                int lastPercent = -1;
                for (long frame = 0; frame < frames; frame++)
                {
                    writer.WriteNextFrame();
                    ReportSparseJocWarning();
                    int percent = (int)Math.Min(100, (frame + 1) * 100 / frames);
                    if (percent > lastPercent) { Console.WriteLine($"progress={percent}%"); lastPercent = percent; }
                }
                writer.Dispose();
                Console.WriteLine("Render complete.");
            }
            finally { ReportSparseJocWarning(); Rendering = false; }
        };
    }

    void RenderToSpeakers(AudioWriter writer)
    {
        Rendering = true;
        try
        {
            long rendered = 0;
            int updateRate = environment.Listener.UpdateRate;
            int lastPercent = -1;
            while (rendered < SelectedTrack.Length)
            {
                float[] samples = environment.Listener.Render();
                ReportSparseJocWarning();
                int frameCount = (int)Math.Min(updateRate, SelectedTrack.Length - rendered);
                int channelCount = Cavern.Listener.Channels.Length;
                if (frameCount < updateRate) Array.Resize(ref samples, frameCount * channelCount);
                if (RenderTarget is DownmixedRenderTarget downmix)
                {
                    downmix.PerformMerge(samples);
                    writer.WriteChannelLimitedBlock(samples, downmix.OutputChannels, channelCount, 0, samples.Length);
                }
                else writer.WriteBlock(samples, 0, samples.Length);
                rendered += frameCount;
                int percent = (int)Math.Min(100, rendered * 100 / SelectedTrack.Length);
                if (percent > lastPercent) { Console.WriteLine($"progress={percent}%"); lastPercent = percent; }
            }
            writer.Dispose();
            Console.WriteLine("Render complete.");
        }
        finally { ReportSparseJocWarning(); Rendering = false; }
    }

    void StreamToSpeakers()
    {
        environment.AttachToListener(SelectedTrack);
        using var output = Console.OpenStandardOutput();
        output.Write(BitConverter.GetBytes(environment.Listener.SampleRate));
        output.Write(BitConverter.GetBytes(RenderTarget.Channels.Length));
        long rendered = 0;
        while (rendered < SelectedTrack.Length)
        {
            float[] samples = environment.Listener.Render();
            ReportSparseJocWarning();
            int frames = (int)Math.Min(environment.Listener.UpdateRate, SelectedTrack.Length - rendered);
            int channels = Cavern.Listener.Channels.Length;
            if (RenderTarget is DownmixedRenderTarget downmix)
            {
                downmix.PerformMerge(samples);
                var compact = new float[frames * downmix.OutputChannels];
                for (int frame = 0; frame < frames; frame++)
                    Array.Copy(samples, frame * channels, compact, frame * downmix.OutputChannels, downmix.OutputChannels);
                samples = compact;
                channels = downmix.OutputChannels;
            }
            byte[] bytes = new byte[frames * channels * sizeof(float)];
            Buffer.BlockCopy(samples, 0, bytes, 0, bytes.Length);
            output.Write(bytes);
            rendered += frames;
        }
    }

    public int Run(string[] args)
    {
        try
        {
            var options = Parse(args);
            OpenContent(options["-input"]);
            int trackIndex = int.Parse(options.GetValueOrDefault("-track", "0"));
            if (trackIndex < 0 || trackIndex >= LoadedFile.Tracks.Count) throw new ArgumentOutOfRangeException("-track", "Track index is outside the file's audio track list.");
            SelectedTrack = LoadedFile.Tracks[trackIndex];
            string layout = options.GetValueOrDefault("-target", "7.1.4");
            RenderTarget = ResolveLayout(layout);
            string format = options.GetValueOrDefault("-format", "ADM_BWF");
            if (!Enum.TryParse(format, true, out Codec codec) || codec is not (Codec.PCM_LE or Codec.ADM_BWF or Codec.ADM_BWF_Atmos))
                throw new ArgumentException("Supported outputs are PCM_LE, ADM_BWF and ADM_BWF_Atmos.");
            ExportFormat = new ExportFormat(codec, string.Empty, 128, codec.ToString());
            if (options.GetValueOrDefault("-metadata-only", "false") == "true")
            {
                environment.AttachToListener(SelectedTrack);
                ObjectMetadataExporter.Write(SelectedTrack, options["-output"], options.GetValueOrDefault("-object-pcm", "false") == "true");
            }
            else if (options.GetValueOrDefault("-stream", "false") == "true") StreamToSpeakers();
            else RenderContent(options["-output"]);
            return 0;
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine(ex);
            return 1;
        }
    }

    static Dictionary<string, string> Parse(string[] args)
    {
        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i < args.Length; i++)
        {
            if (i + 1 >= args.Length || !args[i].StartsWith('-')) throw new ArgumentException($"Invalid argument: {args[i]}");
            result[args[i]] = args[++i];
        }
        foreach (string required in new[] { "-input", "-output" })
            if (!result.ContainsKey(required)) throw new ArgumentException($"Missing required argument {required}.");
        return result;
    }

    static RenderTarget ResolveLayout(string layout)
    {
        ReferenceChannel[] channels = layout.ToUpperInvariant() switch
        {
            "2.0" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight],
            "3.1" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE],
            "5.1" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight],
            "7.1" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.RearLeft, ReferenceChannel.RearRight],
            "9.1" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.RearLeft, ReferenceChannel.RearRight, ReferenceChannel.WideLeft, ReferenceChannel.WideRight],
            "5.1.2" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.TopSideLeft, ReferenceChannel.TopSideRight],
            "5.1.4" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.TopFrontLeft, ReferenceChannel.TopFrontRight, ReferenceChannel.TopRearLeft, ReferenceChannel.TopRearRight],
            "7.1.2" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.RearLeft, ReferenceChannel.RearRight, ReferenceChannel.TopSideLeft, ReferenceChannel.TopSideRight],
            "7.1.4" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.RearLeft, ReferenceChannel.RearRight, ReferenceChannel.TopFrontLeft, ReferenceChannel.TopFrontRight, ReferenceChannel.TopRearLeft, ReferenceChannel.TopRearRight],
            "7.1.6" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.RearLeft, ReferenceChannel.RearRight, ReferenceChannel.TopFrontLeft, ReferenceChannel.TopFrontRight, ReferenceChannel.TopSideLeft, ReferenceChannel.TopSideRight, ReferenceChannel.TopRearLeft, ReferenceChannel.TopRearRight],
            "9.1.2" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.RearLeft, ReferenceChannel.RearRight, ReferenceChannel.WideLeft, ReferenceChannel.WideRight, ReferenceChannel.TopSideLeft, ReferenceChannel.TopSideRight],
            "9.1.4" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.RearLeft, ReferenceChannel.RearRight, ReferenceChannel.WideLeft, ReferenceChannel.WideRight, ReferenceChannel.TopFrontLeft, ReferenceChannel.TopFrontRight, ReferenceChannel.TopRearLeft, ReferenceChannel.TopRearRight],
            "9.1.6" => [ReferenceChannel.FrontLeft, ReferenceChannel.FrontRight, ReferenceChannel.FrontCenter, ReferenceChannel.ScreenLFE, ReferenceChannel.SideLeft, ReferenceChannel.SideRight, ReferenceChannel.RearLeft, ReferenceChannel.RearRight, ReferenceChannel.WideLeft, ReferenceChannel.WideRight, ReferenceChannel.TopFrontLeft, ReferenceChannel.TopFrontRight, ReferenceChannel.TopSideLeft, ReferenceChannel.TopSideRight, ReferenceChannel.TopRearLeft, ReferenceChannel.TopRearRight],
            _ => throw new ArgumentException($"Unsupported Cavern render layout: {layout}")
        };
        return new RenderTarget(layout, channels);
    }

    static bool HasStandardWaveMask(ReferenceChannel[] channels)
    {
        var waveOrder = new Dictionary<ReferenceChannel, int>
        {
            [ReferenceChannel.FrontLeft] = 0, [ReferenceChannel.FrontRight] = 1,
            [ReferenceChannel.FrontCenter] = 2, [ReferenceChannel.ScreenLFE] = 3,
            [ReferenceChannel.RearLeft] = 4, [ReferenceChannel.RearRight] = 5,
            [ReferenceChannel.SideLeft] = 6, [ReferenceChannel.SideRight] = 7,
            [ReferenceChannel.FrontLeftCenter] = 8, [ReferenceChannel.FrontRightCenter] = 9,
            [ReferenceChannel.RearCenter] = 10, [ReferenceChannel.GodsVoice] = 11,
            [ReferenceChannel.TopFrontLeft] = 12, [ReferenceChannel.TopFrontCenter] = 13,
            [ReferenceChannel.TopFrontRight] = 14, [ReferenceChannel.TopRearLeft] = 15,
            [ReferenceChannel.TopRearCenter] = 16, [ReferenceChannel.TopRearRight] = 17
        };
        int previous = -1;
        foreach (ReferenceChannel channel in channels)
        {
            if (!waveOrder.TryGetValue(channel, out int current) || current <= previous) return false;
            previous = current;
        }
        return true;
    }
}

static class Program
{
    static int Main(string[] args) => new RendererApp().Run(args);
}
