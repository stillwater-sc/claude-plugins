---
name: cpp-model-invariant
description: Enforces model-invariant-first C++ code generation. Use when generating C++ classes, data structures, or any code involving state. Requires explicit definition of data model, class invariants, and operation contracts (preconditions/postconditions) BEFORE generating implementation. Prevents premature implementation and ensures correctness-by-design.
---

# C++ Model-Invariant-First Code Generation

Generate C++ code only after explicitly establishing the data model and its contracts. Never skip directly to implementation.

## Mandatory Workflow

Execute phases in order. Do not proceed to a later phase until the current phase is complete and confirmed.

### Phase 1: Model Elicitation

Before any code, establish:

1. **Types**: What class/struct is being defined? What are its member types?
2. **Representation**: How is state stored? (raw members, handles, indices, etc.)
3. **Ownership**: Who owns what? (unique, shared, non-owning)
4. **Relationships**: Associations between types (composition, aggregation, dependency)

Ask clarifying questions if the user's request is ambiguous. Do not assume.

Output: A concise model specification (no code yet).

```
Model: ClassName
Members:
  - name: type [ownership] — purpose
Relationships:
  - RelationType with OtherClass
```

### Phase 2: Invariant Specification

Define class invariants — conditions that must hold after construction and after every public method returns.

For each invariant:
- State the property in plain language
- Identify which members it constrains
- Note if it's checkable at runtime or compile-time only

Common invariant categories:
- **Validity**: non-null pointers, valid handles, initialized state
- **Consistency**: related members stay in sync (size matches capacity, etc.)
- **Bounds**: values within ranges
- **Ordering**: sorted containers, monotonic sequences
- **Resource**: RAII guarantees, lock held iff condition

Output format:
```
Invariants:
  I1: [description] — constrains: member1, member2
  I2: [description] — constrains: member3
```

### Phase 3: Contract Specification

For each public operation (constructor, method, operator):

1. **Preconditions**: What must be true before the call? (caller's responsibility)
2. **Postconditions**: What will be true after the call? (callee's guarantee)
3. **Invariant preservation**: Confirm the operation maintains all class invariants

Output format:
```
Operation: method_name(params) -> return_type
  Pre:  [conditions]
  Post: [conditions]
  Preserves: I1, I2, ...
```

For constructors: postconditions establish the invariants.
For destructors: no preconditions beyond valid object; no postconditions.

### Phase 4: Consistency Validation

Before implementation, verify:

1. **Invariants are establishable**: Constructor postconditions imply all invariants
2. **Invariants are preserved**: Each method's post + pre → invariants still hold
3. **No contradictions**: Preconditions don't conflict with each other or invariants
4. **Completeness**: All state-modifying operations have contracts

If inconsistencies found, return to Phase 2 or 3 to resolve.

### Phase 5: Implementation

Only now generate code. Include contract enforcement based on user preference.

**Contract mechanism selection** (ask if not specified):
- `assert()` — simple, zero overhead in release
- GSL `Expects()`/`Ensures()` — expressive, configurable
- Custom macros — project-specific
- Boost.Contract — full DbC support
- Comments only — documentation without runtime checks

See `references/contract_mechanisms.md` for implementation patterns.

**Code requirements**:
- Place precondition checks at function entry
- Place postcondition checks before return (or use RAII wrapper)
- Provide a private `check_invariant()` method if invariants are runtime-checkable
- Call `check_invariant()` at end of constructors and public methods (debug builds)
- Use modern C++ idioms: RAII, smart pointers, `std::optional`, `std::span`, etc.

## Enforcement Rules

1. **No premature code**: If user asks for implementation without model/invariants, respond with Phase 1 questions first.

2. **Explicit confirmation**: After each phase, summarize and ask user to confirm before proceeding.

3. **Traceability**: In generated code, comment which invariant/contract each check enforces:
   ```cpp
   Expects(index < size());  // Pre: valid index (I2: bounds)
   ```

4. **Iterative refinement**: If implementation reveals model issues, return to earlier phase.

## Quick Reference

| Phase | Output | Proceed When |
|-------|--------|--------------|
| 1. Model | Type + member specification | User confirms model |
| 2. Invariants | Numbered invariant list | User confirms invariants |
| 3. Contracts | Pre/post for each operation | User confirms contracts |
| 4. Validation | Consistency check results | No contradictions |
| 5. Implementation | Code with embedded contracts | — |

## References

- **Contract mechanisms**: See `references/contract_mechanisms.md` for assert/GSL/Boost patterns
- **Invariant patterns**: See `references/invariant_patterns.md` for common invariant idioms
