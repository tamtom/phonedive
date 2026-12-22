"""Patch only the disposable phonedive-native build tree."""
from pathlib import Path

src = Path('Rust/DeviceHubFFI/src')
patches = Path(__file__).resolve().parents[1] / 'Patches'
protocol = src / 'protocol.rs'
text = protocol.read_text()

anchor = """    let mut next_capture = tokio::time::Instant::now();
    let result = 'probe: loop {"""
insert = """    let mut next_capture = tokio::time::Instant::now();
    // Cloned adapters share the authenticated tunnel. Keep launch and native AX UI-tree
    // workers pinned across screenshots and drop them cleanly with the session on disconnect.
    let launches = quick_launch::serve(adapter.clone(), handshake.clone());
    tokio::pin!(launches);
    let ax_trees = ax_tree::serve(adapter.clone(), handshake.clone());
    tokio::pin!(ax_trees);
    let _fast_input_owner = fast_input::Owner::register();
    let result = 'probe: loop {"""
capture_anchor = """        let capture = async {
            tokio::time::sleep_until(capture_at).await;"""
capture_insert = """        let capture = async {
            fast_input::wait_png_resume().await;
            tokio::time::sleep_until(capture_at).await;
            fast_input::wait_png_resume().await;"""
select = "                _ = cancellation.changed() => break 'probe Ok(()),"
if text.count(anchor) != 1 or text.count(select) != 1 or text.count(capture_anchor) != 1:
    raise SystemExit('Unexpected screenshot loop')
text = (
    text.replace(anchor, insert)
    .replace(capture_anchor, capture_insert)
    .replace(select, select + """
                op = fast_input::next_op() => {
                    if let Err(failure) = fast_input::execute(op, &mut universal_hid, keyboard_service_id, &mut indigo_hid, &mut cleanup).await {
                        break 'probe Err(failure);
                    }
                }
                _ = &mut launches => unreachable!("launch worker never completes"),
                _ = &mut ax_trees => unreachable!("ax tree worker never completes"),""")
)
(src / 'quick_launch.rs').write_bytes((patches / 'quick-launch.rs').read_bytes())
(src / 'ax_tree.rs').write_bytes((patches / 'ax-tree.rs').read_bytes())
(src / 'fast_input.rs').write_bytes((patches / 'fast-input.rs').read_bytes())
protocol.write_text(text + '\ninclude!("quick_launch.rs");\ninclude!("ax_tree.rs");\ninclude!("fast_input.rs");\n')

# Attach deterministic key-release completion callbacks to queued keyboard taps.
(src / 'key_completion.rs').write_bytes((patches / 'key-completion.rs').read_bytes())
session = src / 'session.rs'
def replace_once(body, before, after):
    if body.count(before) != 1:
        raise SystemExit(f'Unexpected keyboard path (count={body.count(before)}): {before}')
    return body.replace(before, after)

stext = replace_once(
    session.read_text(),
    '    Keyboard(KeyboardIntent),',
    '    Keyboard(KeyboardIntent, Option<KeyCompletion>),',
)
stext = replace_once(
    stext,
    'self.enqueue_control(ControlCommand::Keyboard(intent), "keyboard_input")',
    '''let completion = if matches!(&intent, KeyboardIntent::Tap { .. }) {
            NEXT_KEY.lock().ok().and_then(|mut slot| slot.take())
        } else { None };
        self.enqueue_control(ControlCommand::Keyboard(intent, completion), "keyboard_input")''',
)
session.write_text(stext + '\ninclude!("key_completion.rs");\n')

ptext = protocol.read_text().replace('ControlCommand::Keyboard(_)', 'ControlCommand::Keyboard(_, _)')
ptext = replace_once(
    ptext,
    'ControlCommand::Keyboard(KeyboardIntent::Tap { .. })',
    'ControlCommand::Keyboard(KeyboardIntent::Tap { .. }, _)',
)
ptext = replace_once(
    ptext,
    'ControlCommand::Keyboard(KeyboardIntent::Tap { usage: 4, modifiers: 0 })',
    'ControlCommand::Keyboard(KeyboardIntent::Tap { usage: 4, modifiers: 0 }, None)',
)
ptext = replace_once(
    ptext,
    'ControlCommand::Keyboard(intent) =>',
    'ControlCommand::Keyboard(intent, completion) =>',
)
ptext = replace_once(
    ptext,
    'handle_keyboard_intent_with_sink(intent, cleanup, &mut sink).await',
    '''handle_keyboard_intent_with_sink(intent, cleanup, &mut sink).await?;
            if let Some(key) = completion { key.released(); }
            Ok(())''',
)
protocol.write_text(ptext)
