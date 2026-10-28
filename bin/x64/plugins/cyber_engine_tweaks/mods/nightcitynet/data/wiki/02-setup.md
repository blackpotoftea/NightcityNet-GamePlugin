# Setup and keys

## What is an API key?

NightCityNet uses online services for the AI and the voices. An **API key** is a password from that
service's website that lets the mod use your account there. Keep it private: anyone who has it can
spend your credit.

## What you need

| Service | Gives you | Without it |
|---|---|---|
| **OpenRouter** | NPCs answer you | Nobody talks, unless you run an AI on your own PC ([below](#no-account)) |
| **Inworld** | NPCs speak out loud, each in their own voice | Subtitles only |
| **OpenAI** | You talk to NPCs with your microphone | You type, or use the local mic ([below](#no-account)) |

## Get the keys

### OpenRouter (the AI)

1. Go to <https://openrouter.ai> and click **Get API Key** to sign up, or log in.

   ![Click Get API Key](img/openrouter_step01_signup.png)

2. Open **API Keys** at <https://openrouter.ai/settings/keys> and click **New Key**.

   ![API Keys, New Key](img/openrouter_step02_api_keys_new_key.png)

3. Give the key a name, pick an expiration and a credit limit (the most this key may spend), then
   click **Create**. Copy the key it shows you and keep it for [Paste them in](#paste-them-in).

   ![Create the key](img/openrouter_step03_create_key.png)

4. Open **Credits** at <https://openrouter.ai/settings/credits> and click **Add Credits**. The
   default AI is paid, so without credit nobody answers.

   ![Credits, Add Credits](img/openrouter_step04_credits_add.png)

5. Pick a payment method, enter an amount (a few dollars is enough to start), and click
   **Purchase**.

   ![Purchase credits](img/openrouter_step05_purchase_credits.png)

### Inworld (voices)

1. Go to <https://inworld.ai> and click **Get Started** to sign up, or **Log in**.

   ![Click Get Started](img/inworld_step01_signup.png)

2. Open **API Keys** at <https://platform.inworld.ai/api-keys> and click **Generate new key**.

   ![API Keys, Generate new key](img/inworld_step02_api_keys_generate.png)

3. Give the key a name, set **Voices** to **Write**, and click **Generate**. If you answer **Yes** to
   the voice-lines question in the setup ([below](#paste-them-in)), the mod copies each character's
   voice from the game into your account, and a key without Write can't. Copy the **Base64
   credentials** value, exactly as shown.

   ![The new key form](img/inworld_step03_new_key_form.png)

4. Open **Billing** and click **Add Credits**.

   ![Billing, Add Credits](img/inworld_step04_billing_add_credits.png)

5. Pick an amount and click **Buy credits**.

   ![Buy credits](img/inworld_step05_buy_credits.png)

### OpenAI (microphone)

1. Go to <https://openai.com>, click **Log in**, then **API Platform**. New here? Sign up.

   ![Log in, API Platform](img/openai_whisper_step01_login_api_platform.png)

2. Open **API keys** at <https://platform.openai.com/api-keys> and click **Create new secret key**.

   ![API keys, Create new secret key](img/openai_whisper_step02_api_keys_create.png)

3. Give the key a name, pick an expiration, and click **Create secret key**. Copy the key it shows
   you. It starts with `sk-`.

   ![The new key form](img/openai_whisper_step03_secret_key_form.png)

4. Open **Settings**, then **Billing**, and click **Buy credits**.

   ![Billing, Buy credits](img/openai_whisper_step04_billing_buy_credits.png)

5. Enter an amount ($5 or more), pick or add a card, and click **Continue**.

   ![Add to credit balance](img/openai_whisper_step05_add_credit_balance.png)

## Paste them in

1. Start the game. A box at the top of the main menu shows the address. To hide it for good, open
   the Cyber Engine Tweaks overlay and press **Don't show this again**.
2. Open <http://127.0.0.1:8477/> in your browser. The setup opens by itself and walks you through
   one setting per page: the AI, the voice, how you talk to NPCs, and three questions: your age, whether to share
   anonymous metrics, and whether you have permission to use the game's own voice lines. **NEXT**
   unlocks once that page's setting works.
3. Paste each key into its box and press **TEST**. A real answer, or a line spoken out loud, means
   it works.
4. On **How you talk**, pick typing, the microphone, or both. The microphone is set up to suit your PC; press
   **START**, say something, press **STOP**, and the page shows what it heard and how long it took.
5. **Main features** shows what you can do in the game: pick one on the left to see it. The last
   page offers a quick tour of the panel. **TOUR** in the left rail runs it again.

For a cloud microphone, set **Microphone** to **Cloud**, enter `https://api.openai.com/v1` as the
address and `gpt-4o-transcribe` as the model, paste the key, and press **SAVE**.

To change a key later, press **SETUP** in the panel's left rail. Keys are saved in a file of your
own outside the mod folder, so a mod update keeps them
([where](06-control-panel.md#where-your-settings-are-kept)).

### The game's voice lines

**Yes** sends a few short clips of each character's lines from the game to your voice service, which
makes that character a voice of their own, and V too. **No** gives everyone, V included, the voice
service's stock voices. Nothing is cloned, and voices you already cloned stay on your account
unused. Until you answer, the mod acts as if you said No, and a strip at the top of the panel asks.
You can change the answer at the top of the **Voices** tab.

## No account

- **Voices:** choose **None (subtitles only)** in the voice drop-down.
- **Microphone:** choose **Local**. It runs on your PC and needs no account, but needs a speech
  model you download once: get `ggml-small.en.bin` from <https://huggingface.co/ggerganov/whisper.cpp>
  and put it in `bin\x64\plugins\cyber_engine_tweaks\mods\nightcitynet\data\models\`.
- **AI:** run Ollama or LM Studio on your own PC, with a model loaded. Needs a strong PC.
  1. On the setup's language model page, hold **HOLD TO SKIP** to get past it.
  2. In the **Settings** tab, set `llm.api_url` to `http://localhost:11434/v1` (Ollama) or
     `http://localhost:1234/v1` (LM Studio).
  3. Set `llm.model` to the name of the model you loaded.
