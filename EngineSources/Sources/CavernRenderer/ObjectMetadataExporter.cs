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

/// Reconstructs ADM movement blocks without writing, mixing or playing audio.
/// Each committed record is a little-endian UInt32 length followed by ADM XML.
/// The decoder's sample positions supply rtime; the host's PCM clock selects it.
static class ObjectMetadataExporter {
    public static void Write(CavernizeTrack track, string path) {
        var renderer = track.Renderer;
        using var output = new BinaryWriter(new FileStream(path, FileMode.CreateNew,
            FileAccess.Write, FileShare.Read));
        int firstObject = renderer is EnhancedAC3Renderer eac3
            ? renderer.Objects.Count - eac3.DynamicObjects : renderer.Objects.Count;
        int rate = track.SampleRate;
        const int updateRate = 64;
        long cursor = 0;
        while (cursor < track.Length && renderer.HasObjects && firstObject < renderer.Objects.Count) {
            var channels = Enumerable.Range(firstObject, renderer.Objects.Count - firstObject)
                .Select(i => new ADMChannelFormat($"AC_0003{0x1001 + i:x4}", $"Object {i - firstObject + 1}",
                    ADMPackType.Objects) { Blocks = new List<ADMBlockFormat>() }).ToArray();
            long end = Math.Min(track.Length, cursor + rate / 4);
            while (cursor < end) {
                int count = (int)Math.Min(updateRate, track.Length - cursor);
                renderer.Update(count);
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
