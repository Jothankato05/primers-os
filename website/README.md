# PRIMERS OS website

The public site: one page of plain HTML, CSS and a little JavaScript. No
build step, no framework, no cookies, no requests to other sites. It is
at <https://os.primersgroup.ng>, hosted on Vercel (project `primers-os`), not
on GitHub Pages, which carries the signed update source. Merging to `master`
doesn't publish it (the two merges so far didn't): start a production
deployment of `master` in Vercel afterwards.

Try it locally:

```bash
python3 -m http.server 8000 --directory website
```

## When a new version is released

In `index.html`, change:

- the version and date under the headline and in the download section;
- the download address, file size and SHA-256 (from the release's `SHA256SUMS`);
- the measurements, from that release's run in `docs/benchmarks.md`;
- the release list, and what "Before you rely on it" says.

Every claim should be true of the version people download, not of the next one.

## Pictures and type

- `img/exam.webp` and `img/login.webp` come from `docs/screenshots/`.
- `img/share.png` is the picture shown when the address is shared.
- `fonts/bricolage.woff2` is Bricolage Grotesque, cut down to the characters
  the site uses (SIL Open Font License, `fonts/OFL.txt`). If the text needs
  another character, such as ₦, cut the font again with it added.
- Colours and logo rules: `branding/primers-os-logo/README.md`.
