<!-- Feature template. Reach it with ?template=feature.md on the compare URL. -->

## The feature

<!-- What a user can do after this that they could not do before. -->

## Why now

<!-- The need this meets. Link the issue or discussion: Closes #123 -->

## How it works

<!-- The design in a few lines: the entry point, what it reads, what it writes,
     and where its state lives. Name the files a reviewer should start with. -->

## Configuration and defaults

<!-- Any new flag, config key or environment variable, with its default and
     what happens when it is absent. New config belongs in a YAML file, not
     hardcoded - say which file. -->

## How this was tested

<!-- Commands and output. Include the failure paths, not only the happy one. -->

```
```

## Compatibility

- [ ] Nothing existing changes behaviour
- [ ] Behaviour changes, and the change is described above
- [ ] Breaking: the migration is described above

## Checklist

- [ ] New behaviour is covered by a test, and the test runs in CI
- [ ] Docs and `README.md` updated
- [ ] Naming follows the conventions already in this area of the codebase
- [ ] No secrets, personal paths, internal hostnames or real email addresses
- [ ] Failure modes are explicit: how it fails, how it recovers, what state it leaves
