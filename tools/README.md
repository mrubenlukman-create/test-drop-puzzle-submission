# Studio (level editor + art helper)

Small local tools I built for this test (Windows PowerShell 5.1, no install needed).

- `serve.ps1` - tiny local web server for playtesting the game (`powershell -File tools\serve.ps1`, then open http://127.0.0.1:8123/game.html).
- `studio.ps1` + `studio.html` + `studio_common.ps1` - the Studio: level editor (board, decks, cuts, seeds, winnability check with the solver) and an optional art generator that sends the prompts in `gemini_prompts/` to the Gemini API. I did not use the generator for the final art (I generated the pictures by hand in the Gemini app); the level editor is what I used.
- `gen_one.ps1` - helper that generates a single picture from one prompt.

They expect the game files (`game.html`, `engine.js`, `pictures/`) next to this folder, as in my working copy. No API key is stored here; the generator reads one from the environment only if you set it yourself.

The playable game itself is hosted at https://mrubenlukman-create.github.io/test-drop-puzzle/
