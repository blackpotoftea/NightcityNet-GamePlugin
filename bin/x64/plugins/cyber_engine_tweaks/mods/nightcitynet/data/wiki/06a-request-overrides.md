# Request overrides

Advanced. Most people never need this page.

Every service the mod talks to (the AI model, Inworld, ElevenLabs, your own voice server) has a box
in **Settings** called **request overrides**. Whatever you put in it is added to every request the mod
sends to that service, and it is added last, so it wins over anything the mod sets itself. Use it for
a setting the service has and the mod has no field for.

## Where they are

Open the [control panel](06-control-panel.md), go to **Settings**, and find the section:

| Section | Field | What it changes |
|---|---|---|
| **llm** | request overrides | Every reply a character speaks |
| **llm** | background request overrides | The work nobody waits on: memories, summaries, facts |
| **llm** | persona, gm, resolver, addressee, vision, summary, consolidate, facts, rank, events, affect request overrides | That one job only |
| **inworld** | request overrides | Speaking a line |
| **inworld** | clone request overrides | Making a new voice |
| **inworld** | preview request overrides | Playing a voice sample |
| **elevenlabs** | the same three | The same three requests |
| **http** | request overrides | Speaking a line on your own voice server |

Type a JSON object into the box and click outside it to save. If the text is not valid JSON, the box
says so and nothing is saved.

## Examples

A livelier Inworld voice (**inworld → request overrides**):

```json
{ "temperature": 1.0 }
```

A local Chatterbox server (**http → request overrides**):

```json
{ "temperature": 0.7, "exaggeration": 0.5, "cfg_weight": 0.3 }
```

ElevenLabs voice settings (**elevenlabs → request overrides**):

```json
{ "voice_settings": { "stability": 0.4, "similarity_boost": 0.8 } }
```

## The rules

- **`null` removes a setting.** `{ "temperature": null }` means "do not send temperature at all". This
  works only at the top level, not inside a nested object.
- **Nothing checks what you type.** A service usually ignores a setting it does not know, and
  sometimes refuses the whole request. If voices or replies stop after a change, the log shows the
  failed request ([Troubleshooting](07-troubleshooting.md)).
- **The llm job boxes start as `null`, which means "copy another box".** Which one depends on the job:

  | Job | Its own model is empty | Its own model is set |
  |---|---|---|
  | persona | copies the chat box | copies the background box |
  | resolver | copies the chat box | sends nothing extra |
  | gm, addressee, summary, consolidate, facts, rank, events, affect | copies the background box | sends nothing extra |
  | vision | copies the chat box | copies the chat box |

  "Sends nothing extra" is on purpose: settings written for one model can break another.
- **`{}` and `null` are different.** `{}` sends nothing extra. `null` copies another box, so a setting
  in the chat or background box also reaches every job that copies it.

## OpenRouter routing

Which OpenRouter providers serve your requests is set in **llm → provider**, not here. That one
applies to every call the mod makes. Settings shows its two fields, **provider.sort** and
**provider.ignore**.

For a routing option Settings does not show, such as `order` or `allow_fallbacks`, put a whole
`provider` block into a request overrides box. For example, in **llm → request overrides**:

```json
{
  "provider": {
    "order": ["Cloudflare"],
    "sort": "latency",
    "ignore": ["CoreWeave", "Phala", "Venice"]
  }
}
```

A `provider` block in a box **replaces** **llm → provider** for that job, and for every job that
copies that box. It does not add to it. Copy in the `sort` and `ignore` you still want.

**Do not combine a short `order` (or `only`) list with `"allow_fallbacks": false`.** If those
providers are down, every reply fails, and the error looks like a bad API key.

## Older config files

Before October 2026 these boxes were called `extra` (`llm.extra`, `inworld.clone_extra`, and so on). A
config file that still uses the old names keeps working. If a section has both names, the new one
wins.
