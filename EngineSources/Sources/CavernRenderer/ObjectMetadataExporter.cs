using System.Globalization;
using System.Numerics;
using System.Text;
using System.Xml;
using Cavern;
using Cavern.Format.Common;
using Cavern.Format.Renderers;
using Cavern.Format.Transcoders.AudioDefinitionModelElements;
using Cavernize.Logic.Models;

namespace CavernRenderer;

/// Reconstructs ADM movement blocks. Optional PCM records carry actual object samples.
/// Each committed record is a little-endian UInt32 length followed by ADM XML.
/// The decoder's sample positions supply rtime; the host's PCM clock selects it.
static class ObjectMetadataExporter {
    public static void Write(CavernizeTrack track, string path, bool withPCM = false) {
        var renderer = track.Renderer;
        using var output = new BinaryWriter(path == "-" ? Console.OpenStandardOutput() :
            new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read));
        int firstObject = renderer is EnhancedAC3Renderer eac3
            ? renderer.Objects.Count - eac3.DynamicObjects : renderer.Objects.Count;
        int rate = track.SampleRate;
        const int updateRate = 64;
        long cursor = 0;
        // Resolve the LFE channel before publishing the first record. Cavern
        // may populate its output matrix lazily during the first update; the
        // stream header must nevertheless keep one stable channel topology.
        int lfe = renderer is EnhancedAC3Renderer enhanced
            ? enhanced.GetLFEPosition()
            : Enumerable.Range(0, renderer.Objects.Count)
                .FirstOrDefault(i => renderer.Objects[i].LFE, -1);
        while (cursor < track.Length && renderer.HasObjects && firstObject < renderer.Objects.Count) {
            var channels = Enumerable.Range(firstObject, renderer.Objects.Count - firstObject)
                .Select(i => new ADMChannelFormat($"AC_0003{0x1001 + i:x4}", $"Object {i - firstObject + 1}",
                    ADMPackType.Objects) { Blocks = new List<ADMBlockFormat>() }).ToArray();
            long begin = cursor;
            long end = Math.Min(track.Length, cursor + rate / 4);

            using var pcmMemory = new MemoryStream();
            using var pcm = new BinaryWriter(pcmMemory);
            var objectIndices = Enumerable.Range(firstObject, renderer.Objects.Count - firstObject)
                .Where(i => !renderer.Objects[i].LFE).ToArray();
            while (cursor < end) {
                int count = (int)Math.Min(updateRate, track.Length - cursor);
                // Cavern retains a 32-sample synthesis timeslot between updates;
                // varying the request size mid-timeslot invalidates that cache.
                var samples = renderer.GetNextObjectSamples(updateRate);
                if (withPCM) {
                    for (int frame = 0; frame < count; frame++) {
                        foreach (int index in objectIndices) pcm.Write(samples[index][frame]);
                        if (lfe >= 0) pcm.Write(samples[lfe][frame]);
                    }
                }
                for (int i = firstObject; i < renderer.Objects.Count; ++i) {
                    var source = renderer.Objects[i];
                    if (source.LFE) continue;
                    var blocks = channels[i - firstObject].Blocks;
                    // ADMChannelFormat.Serialize converts Cavern's height/depth
                    // axes to ADM Y/Z exactly once.
                    Vector3 position = Vector3.Clamp(source.Position / Listener.EnvironmentSize,
                        new Vector3(-1), Vector3.One);
                    var duration = new ADMTimeSpan(count / (double)rate);
                    if (blocks.Count > 0 && blocks[^1].Position == position)
                        blocks[^1].Duration = new ADMTimeSpan((cursor + count) / (double)rate) - blocks[^1].Offset;
                    else blocks.Add(new ADMBlockFormat {
                        Offset = new ADMTimeSpan(cursor / (double)rate), Duration = duration,
                        Interpolation = duration, Position = position
                    });
                }
                cursor += count;
            }
            Commit(output, channels, cursor / (double)rate);
            if (withPCM) {
                byte[] bytes = pcmMemory.ToArray();
                output.Write((uint)(16 + bytes.Length) | 0x80000000u);
                output.Write((uint)rate);
                output.Write((uint)objectIndices.Length);
                output.Write((uint)(cursor - begin));
                output.Write(lfe >= 0 ? 1u : 0u);
                output.Write(bytes);
                output.Flush();
            }
        }
        if (cursor == 0) Commit(output, [], track.Length / (double)rate);
        if (renderer is EnhancedAC3Renderer decoded && decoded.WorkedAround)
            Console.Error.WriteLine("[WARN] Cavern encountered sparse JOC; object reconstruction uses Cavern's supported metadata interpretation.");
    }

    static void Commit(BinaryWriter output, ADMChannelFormat[] channels, double until) {
        using var memory = new MemoryStream();
        using (var xml = XmlWriter.Create(memory, new XmlWriterSettings { Encoding = new UTF8Encoding(false) })) {
            xml.WriteStartElement("audioFormatExtended");
            xml.WriteAttributeString("availableUntil", until.ToString("R", CultureInfo.InvariantCulture));
            foreach (var channel in channels) if (channel.Blocks.Count > 0) channel.Serialize(xml);
            xml.WriteEndElement();
        }
        var bytes = memory.ToArray();
        output.Write((uint)bytes.Length);
        output.Write(bytes);
        output.Flush(); // Publish only complete records. No audio data enters this file.
    }
}
