---
name: cpp-review
description: Modern C++ (C++17/20/23) code review of the given files or directory, with line-by-line suggestions and the reasoning for each.
argument-hint: <files, directory or symbol>
disable-model-invocation: true
---

Perform a comprehensive modern C++ code review of: $ARGUMENTS

Focus on these areas:

1. **Modern C++ Standards (C++17/20/23)**
   - Use of auto, structured bindings, and concepts
   - Range-based algorithms and views
   - Smart pointers over raw pointers
   - RAII compliance

2. **Performance and Efficiency**
   - Move semantics usage
   - Unnecessary copies and allocations
   - Cache-friendly data structures
   - Constexpr opportunities

3. **Safety and Correctness**
   - Exception safety guarantees
   - Resource management
   - Undefined behavior risks
   - Thread safety issues

4. **API Design**
   - Function signatures and const-correctness
   - Template design and SFINAE usage
   - Naming conventions and readability

Provide specific line-by-line suggestions with modern C++ alternatives. Include reasoning for each recommendation.
