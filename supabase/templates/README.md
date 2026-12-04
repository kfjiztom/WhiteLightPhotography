# Sign-in email

`sign-in-email.html` is the email people receive when they sign in to the portal. It shows a
code to type and a button to tap.

Supabase sends this email, so the template is pasted into the Supabase dashboard:

1. Open **Authentication**, then **Emails** (called **Email Templates** in some versions).
2. Paste the file's contents into **both** of these templates, since a first sign-in uses one and later sign-ins use the other:
   - **Confirm signup**. Subject: `Your White Light Photo Works sign-in code`
   - **Magic Link**. Subject: `Your White Light Photo Works sign-in code`
3. Save each one.

Also set **Authentication**, **URL Configuration**:

- **Site URL**: the portal address, for example `https://whitelightphotoworks.netlify.app/portal/`
- **Redirect URLs**: add the same address.

Without the Site URL, the button in the email sends people to `localhost`. The code still works either way.
