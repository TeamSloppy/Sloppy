---
name: web-forms
description: Use Sloppy’s built-in browser to fill a website form, prepare a request, or complete an online application with review.
---

Start with browser.open using the exact address supplied by the user. If the site is unknown, search for it and verify the host before continuing. Use browser.read to find visible fields. Reuse user-provided data and approved memory only. Collect missing details in one short question. Never guess a value or request passwords, verification codes or payment data. Leave sensitive fields to the user on the site.

Use a single browser.fill with the latest refs for related fields. For select controls pass an option exactly as shown. Do not consent to terms, marketing or legal declarations on the user's behalf. Read the resulting page to check validation. Summarize what is filled and what remains. Leave the form open for review. Only if the user requested submission, use browser.click on the reviewed control and wait for confirmation. Verify the resulting page before claiming success. Never retry a submission on ambiguous results.
