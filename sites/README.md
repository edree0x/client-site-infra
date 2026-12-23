# sites/

One directory per deployed site, created by `make new-site`. This folder ships empty: the repo
holds templates and placeholders, and the real sites live on the server with their `.env` files
(gitignored) beside them.

A site directory looks like:

```
sites/client-a/
  docker-compose.yml   # copy of stacks/sites/<stack>, domain rendered in - committed
  .env                 # database passwords, domain - gitignored, in the password manager
  app/                 # only for stacks with a build context
```
