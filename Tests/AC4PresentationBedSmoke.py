"""Exercise the actual ADM slot mapping without requiring private media."""
from pathlib import Path
import sys
from xml.etree import ElementTree as XML

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'EngineSources/Sources/SpecAC4'))
from adm_master import BED_ORDER, split_presentation_bed


def check(labels, expected_bed):
    speakers = {}
    for index, label in enumerate(labels):
        channel = XML.Element('audioChannelFormat', typeDefinition='DirectSpeakers')
        XML.SubElement(XML.SubElement(channel, 'audioBlockFormat'), 'speakerLabel').text = label
        speakers[label] = index, channel
    objects = split_presentation_bed(speakers)
    assert list(speakers) == expected_bed
    assert [slot for slot, _ in objects] == list(range(len(expected_bed), len(labels)))
    for _, channel in objects:
        assert channel.get('typeDefinition') == 'Objects'
        assert channel.find('audioBlockFormat/speakerLabel') is None
        assert channel.findtext('audioBlockFormat/position[@coordinate="Z"]') == '1'


base = BED_ORDER[:6]
surround = base + ['Lb', 'Rb']
heights = ['Tfl', 'Tfr', 'Tbl', 'Tbr']
check(base, base)
check(base + heights, base)
check(surround + heights, surround)
check(surround + ['Tsl', 'Tsr'], surround + ['Tsl', 'Tsr'])
