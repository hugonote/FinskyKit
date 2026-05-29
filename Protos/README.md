# Protobuf Schemas

These are the minimal protobuf schemas used by FinskyKit. The generated Swift files are checked in under `Sources/FinskyKit/Proto`.

Warning: the checked-in generated Swift currently contains manual compatibility edits. Regenerating from these `.proto` files without updating the schemas and preserving those edits will break parsing.

Regeneration starts with:

```sh
protoc --swift_out=Sources/FinskyKit/Proto Protos/GSF.proto Protos/DFE.proto
```

The checked-in Swift files intentionally keep `Finsky_GSF_*` and `Finsky_DFE_*` names. If vanilla plugin output uses package-derived names, preserve the existing prefix or update the internal call sites in the same change.
