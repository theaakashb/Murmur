# Visual rules

`DesignSystem.swift` holds the palettes, type, buttons and shared controls; use them instead of new colors. These rules are what the code cannot state.

- The only theme colors are neutral white, black or grayscale (equal RGB channels), and the one royal-blue accent (`Palette.accent`, the same in both appearances). No green, sage, olive, teal, cream or tinted gray; no second pastel-blue brand and no large tinted canvas.
- Use the accent for primary actions, selection, links, icons and progress. If small accent text fails contrast on a dark surface, use a neutral label with an accent indicator or fill; do not change the accent. Primary-button labels, focus and disabled states must stay legible.
- Broad surfaces are neutral. Illustration uses neutral ink and paper plus the accent.
- Native semantic text styles, legibility, keyboard operation, reduced motion and accessible contrast take precedence over marketing typography. Keep Mac conventions; settings stay compact.
- Support light and dark appearances. Check both, and the compact window size, with the `app/check_ui.sh` fixtures (`--help` lists the flags) before changing a shared token.
- A shared token change may touch notification and alert surfaces visually, but never their triggers, timing, wording, actions, focus handling, sounds or lifecycle.
