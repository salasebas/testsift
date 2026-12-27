# Run the tests

Use `task check` for Ruby lint, unit tests, and the smoke benchmark.
Choose a narrower task to investigate a failure.

| Suite | Command |
| --- | --- |
| Unit | `task test:unit` |
| Backend contracts | `task test:contract` |
| Integration | `task test:integration` |
| Properties | `task test:property` |
| Fuzz | `task test:fuzz:smoke` |
| Mutation | `task test:mutation:smoke` |

For a property failure, reproduce the counterexample that Rantly prints.
For a fuzz failure, run the printed command with the same `SEED` and
`ITERATIONS` from the repository root.

See the [test tasks](../taskfiles/test.yml) for individual integrations
and the [mutation tasks](../taskfiles/test-mutation.yml) for thresholds.
