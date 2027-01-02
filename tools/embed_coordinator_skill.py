"""Keep the compiled fallback in sync without writing into the checkout during builds."""
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
source = root / 'app/resources/skills/coordinator/SKILL.md'
target = root / 'app/modules/AIChat/CoordinatorSkillFallback.swift'
text = source.read_bytes().decode('utf-8')
if not text.strip() or '\r' in text:
    sys.exit('Expected a nonempty coordinator SKILL.md with LF line endings.')

# Keep the final newline and choose a Swift raw string delimiter the text cannot close or interpolate.
delimiter = '#'
while '"""' + delimiter in text or '\\' + delimiter in text:
    delimiter += '#'
swift = ('// Generated from app/resources/skills/coordinator/SKILL.md by tools/embed_coordinator_skill.py.\n'
         f'let embeddedCoordinatorSkill = {delimiter}"""\n{text}\n"""{delimiter}\n').encode('utf-8')
if sys.argv[1:] == ['--check']:
    if not target.is_file() or target.read_bytes() != swift:
        sys.exit('Coordinator skill changed. Run python3 tools/embed_coordinator_skill.py and commit the fallback.')
elif not sys.argv[1:]:
    target.write_bytes(swift)
else:
    sys.exit('Usage: python3 tools/embed_coordinator_skill.py [--check]')
