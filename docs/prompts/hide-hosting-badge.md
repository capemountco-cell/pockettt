# Prompt: hide the "Edit with Lovable" badge

Paste this into Claude Code (or any coding agent) inside the project's repo.

---

The published site shows Lovable's floating "Edit with Lovable" badge in the
bottom-right corner. On mobile it sits on top of our buttons and blocks taps.
Remove it from view.

1. Confirm what the badge is: fetch the live site's HTML and find the injected
   element and its CSS (it is `#lovable-badge`, with children such as
   `#lovable-badge-cta` and `#lovable-badge-close`). Check whether its
   `display` rule uses `!important`; it normally does not.
2. Add this to the app's global stylesheet (the one imported by the root
   layout, e.g. `src/styles.css` or `src/index.css`), with a one-line comment
   saying why:

   ```css
   /* Hosting injects a floating badge that covers the mobile nav. Hide it. */
   #lovable-badge {
     display: none !important;
   }
   ```

3. Run the project's build, typecheck and lint, and fix anything they report.
4. Commit, merge to the default branch, then publish the Lovable project
   (merging alone does not update the live site).
5. Verify on the live site, not from the tool's success message: load it in a
   real browser at 390×844 and confirm `getComputedStyle(#lovable-badge).display`
   is `none` and the bottom buttons can be tapped. If the live bundle hash has
   not changed, say the publish has not landed yet.

Note: Lovable's own "Hide Lovable badge" toggle (Project Settings) is a
paid-plan feature. Hiding it with CSS on a free plan may go against their
terms; once the plan is paid, turn the toggle on as well.
