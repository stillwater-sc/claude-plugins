---
name: cpp-optimize
description: Performance analysis of the given C++ code (complexity, memory layout, compiler optimizations, concurrency), with estimated impact for each suggestion.
argument-hint: <files, directory or symbol>
disable-model-invocation: true
---

Analyze performance characteristics of: $ARGUMENTS

Examine these optimization opportunities:

1. **Algorithmic Complexity**
   - Time and space complexity analysis
   - STL algorithm usage vs hand-written loops
   - Data structure selection efficiency

2. **Memory Patterns**
   - Cache locality and data layout
   - Memory allocation patterns
   - Move vs copy operations
   - Small object optimization opportunities

3. **Compiler Optimizations**
   - Inline function candidates
   - Constexpr evaluation opportunities
   - Branch prediction hints
   - Template instantiation costs

4. **Concurrency Optimization**
   - Lock contention analysis
   - Atomic operations vs mutexes
   - Thread-local storage opportunities
   - Lock-free data structure candidates

Provide measurable optimization suggestions with estimated performance impact and implementation complexity.
