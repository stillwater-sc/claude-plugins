# Common Invariant Patterns

Reusable patterns for expressing class invariants in C++.

## 1. Validity Invariants

### Non-null Pointer/Handle
```
Invariant: ptr_ != nullptr (after construction)
```
Enforcement options:
- Use `gsl::not_null<T*>` — compile-time + runtime
- Use references where possible — compile-time only
- Check in `check_invariant()` — runtime

### Valid Handle/Index
```
Invariant: handle_ refers to a valid resource OR handle_ is null-state
```
Pattern: Define and check against a sentinel value.
```cpp
static constexpr Handle invalid_handle{};
bool check_invariant() const { 
    return handle_ == invalid_handle || resource_exists(handle_); 
}
```

### Initialized State
```
Invariant: object is in a valid, usable state (not moved-from)
```
Pattern: Use a boolean flag or state enum.
```cpp
enum class State { valid, moved_from };
State state_ = State::valid;
```

## 2. Consistency Invariants

### Size-Capacity Relationship
```
Invariant: size_ <= capacity_
Invariant: capacity_ > 0 implies data_ != nullptr
```
```cpp
bool check_invariant() const {
    return size_ <= capacity_ 
        && (capacity_ == 0 || data_ != nullptr);
}
```

### Synchronized Members
```
Invariant: cache reflects current state of source
```
Options:
- Recompute cache on every access (no invariant needed)
- Invalidate cache on mutation, recompute lazily
- Track dirty flag: `!dirty_ implies cache_ == compute(source_)`

### Bidirectional Consistency
```
Invariant: if A points to B, then B points back to A
```
Pattern: Encapsulate the link operation.
```cpp
void link(Node& other) {
    // Detach both ends first, or a node already linked keeps pointing at `other`
    // (A.link(B); C.link(B) would leave A.next_ == &B but B.prev_ == &C).
    if (next_) next_->prev_ = nullptr;
    if (other.prev_) other.prev_->next_ = nullptr;
    next_ = &other;
    other.prev_ = this;
    // Invariant re-established for every node touched
}
```

## 3. Bounds Invariants

### Range Membership
```
Invariant: min_ <= value_ <= max_
```
```cpp
class Clamped {
    int value_, min_, max_;
    bool check_invariant() const { 
        return min_ <= value_ && value_ <= max_; 
    }
public:
    // The constructor establishes the invariant; std::clamp needs min <= max.
    Clamped(int v, int min, int max) : value_(0), min_(min), max_(max) {
        Expects(min <= max);
        set(v);
    }
    void set(int v) { 
        value_ = std::clamp(v, min_, max_);  // Invariant preserved by construction
    }
};
```

### Non-negative / Positive
```
Invariant: count_ >= 0
Invariant: size_ > 0
```
Consider using unsigned types or strong types:
```cpp
class PositiveInt {
    int value_;  // private: a public member would let `p.value = 0` bypass the check
public:
    explicit PositiveInt(int v) : value_(v) { Expects(v > 0); }
    int value() const { return value_; }
};
```

### Collection Bounds
```
Invariant: all indices in index_list_ are < data_.size()
```
Expensive to check — consider validating on insertion only.

## 4. Ordering Invariants

### Sorted Container
```
Invariant: elements are in non-decreasing order
```
```cpp
bool check_invariant() const {
    return std::is_sorted(begin(), end());
}
```
For performance, check only in debug builds.

### Heap Property
```
Invariant: for all i, data_[i] >= data_[2i+1] and data_[i] >= data_[2i+2]
```
```cpp
bool check_invariant() const {
    return std::is_heap(data_.begin(), data_.end());
}
```

### Monotonic Sequence
```
Invariant: timestamps are strictly increasing
```
Pattern: Check only on insertion.
```cpp
void append(Timestamp t) {
    Expects(entries_.empty() || t > entries_.back().time);
    entries_.push_back({t, ...});
}
```

## 5. Resource Invariants

### RAII Ownership
```
Invariant: resource is valid iff handle_ != null-state
```
Standard pattern:
```cpp
class FileHandle {
    FILE* fp_ = nullptr;
public:
    ~FileHandle() { if (fp_) fclose(fp_); }
    // Invariant: fp_ valid implies file is open
};
```

### Lock Held
```
Invariant: lock is held iff in critical section
```
Use `std::lock_guard` or `std::unique_lock` — invariant enforced by RAII.

### Reference Counting
```
Invariant: ref_count_ > 0 implies object is alive
Invariant: ref_count_ == 0 implies pending destruction
```

## 6. Relational Invariants (Multi-object)

### Parent-Child
```
Invariant: child.parent() == this for all children in children_
```
```cpp
void add_child(Node& child) {
    Expects(child.parent_ == nullptr);
    children_.push_back(&child);
    child.parent_ = this;
    // Invariant established
}
```

### Unique Membership
```
Invariant: element appears in exactly one container
```
Hard to enforce — typically use design constraints (ownership semantics).

### Graph Consistency
```
Invariant: edge (u, v) exists implies u and v are valid nodes
```
```cpp
bool check_invariant() const {
    for (auto& [u, v] : edges_) {
        if (!has_node(u) || !has_node(v)) return false;
    }
    return true;
}
```

## Expressing Invariants in Code

### Private Invariant Checker
```cpp
class Widget {
    // ... members ...
    
    bool check_invariant() const noexcept {
        // Return false on any violation
        if (size_ > capacity_) return false;
        if (capacity_ > 0 && data_ == nullptr) return false;
        return true;
    }
    
public:
    void mutate() {
        // ... modify state ...
        assert(check_invariant());
    }
};
```

### Invariant as Concept (C++20)
A requires-expression obeys access control, so a concept cannot call the private
`check_invariant()` above: `Invariant<Widget>` would be false. Keep the checker private and
expose a read-only adapter for the concept:
```cpp
class Widget {
    bool check_invariant() const noexcept;  // private, as above
public:
    bool invariant_holds() const noexcept { return check_invariant(); }
};

template<typename T>
concept Invariant = requires(const T& t) {
    { t.invariant_holds() } -> std::same_as<bool>;
};

template<Invariant T>
void debug_validate(const T& obj) {
    assert(obj.invariant_holds());
}
```

### Compile-time Invariants
Use `static_assert` for invariants checkable at compile time:
```cpp
template<size_t N>
class FixedBuffer {
    static_assert(N > 0, "Buffer size must be positive");
    std::array<char, N> data_;
};
```

## Invariant Verification Strategies

| Strategy | When to Check | Cost | Coverage |
|----------|--------------|------|----------|
| Constructor + public methods | After each | O(invariant) per call | Full |
| Mutation only | After state changes | Lower | Partial |
| Entry + exit | Before and after | 2× | Catches caller errors |
| Sampling | Random subset | Amortized | Probabilistic |
| External | Separate validation pass | On demand | Batch verification |
