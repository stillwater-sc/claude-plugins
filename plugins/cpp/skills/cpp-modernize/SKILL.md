---
name: cpp-modernize
description: Rewrite legacy C++ in the given files with modern equivalents (casts, smart pointers, ranges, concepts, scoped enums), with before/after comparisons.
argument-hint: <files, directory or symbol>
disable-model-invocation: true
---

Analyze and modernize the C++ code: $ARGUMENTS

Transform legacy patterns to modern C++ equivalents:

1. **Replace C-style constructs**
   - Raw arrays → std::array/std::vector
   - C-style casts → static_cast/dynamic_cast
   - Manual memory management → smart pointers
   - Function pointers → std::function/lambdas

2. **Apply modern idioms**
   - Range-based for loops
   - Structured bindings for multiple returns
   - std::optional for nullable returns
   - Fold expressions for variadic templates

3. **Enhance type safety**
   - Scoped enums over plain enums
   - Using declarations over typedefs
   - Concepts for template constraints

4. **Optimize for performance**
   - Emplace operations over insert
   - Move semantics where applicable
   - Constexpr functions and variables

Show before/after comparisons with explanations of the benefits.
