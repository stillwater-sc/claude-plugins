# Contract Enforcement Mechanisms in C++

Patterns for runtime contract checking. Choose based on project requirements.

## 1. Standard `assert()`

Zero overhead in release builds (`NDEBUG` defined).

```cpp
#include <cassert>

class Buffer {
public:
    char& operator[](size_t i) {
        assert(i < size_);  // Pre: valid index
        return data_[i];
    }
    
    void resize(size_t n) {
        assert(n <= capacity_);  // Pre: fits in capacity
        size_ = n;
        assert(check_invariant());  // Post: invariant preserved
    }

private:
    bool check_invariant() const {
        return data_ != nullptr && size_ <= capacity_;
    }
};
```

**Pros**: Universal, no dependencies, zero release cost  
**Cons**: No distinction between pre/post, aborts on failure

## 2. GSL `Expects()` / `Ensures()`

From Microsoft's Guidelines Support Library. Semantically clear.

```cpp
#include <gsl/gsl>

class Buffer {
public:
    char& operator[](size_t i) {
        Expects(i < size_);  // Precondition
        return data_[i];
    }
    
    [[nodiscard]] size_t find(char c) const {
        Expects(data_ != nullptr);
        auto pos = /* search logic */;
        Ensures(pos <= size_);  // Postcondition
        return pos;
    }
};
```

**Configuration** (define before include):
- `GSL_TERMINATE_ON_CONTRACT_VIOLATION` — call `std::terminate()` (default)
- `GSL_THROW_ON_CONTRACT_VIOLATION` — throw `gsl::fail_fast`
- `GSL_UNENFORCED_ON_CONTRACT_VIOLATION` — no runtime check

**Pros**: Readable, configurable behavior  
**Cons**: External dependency

## 3. Custom Contract Macros

Project-specific, full control over behavior.

```cpp
// contract.hpp
#ifdef ENABLE_CONTRACTS
    #define PRECONDITION(cond, msg) \
        do { if (!(cond)) ::contract::violation("Pre", #cond, msg, __FILE__, __LINE__); } while(0)
    #define POSTCONDITION(cond, msg) \
        do { if (!(cond)) ::contract::violation("Post", #cond, msg, __FILE__, __LINE__); } while(0)
    #define INVARIANT(cond) \
        do { if (!(cond)) ::contract::violation("Inv", #cond, "", __FILE__, __LINE__); } while(0)
#else
    #define PRECONDITION(cond, msg) ((void)0)
    #define POSTCONDITION(cond, msg) ((void)0)
    #define INVARIANT(cond) ((void)0)
#endif

namespace contract {
    [[noreturn]] inline void violation(
        const char* kind, const char* cond, const char* msg,
        const char* file, int line) 
    {
        std::cerr << kind << " violation: " << cond;
        if (msg[0]) std::cerr << " (" << msg << ")";
        std::cerr << " at " << file << ":" << line << "\n";
        std::abort();
    }
}
```

Usage:
```cpp
void transfer(Account& from, Account& to, Money amount) {
    PRECONDITION(amount > 0, "amount must be positive");
    PRECONDITION(from.balance() >= amount, "insufficient funds");
    
    from.withdraw(amount);
    to.deposit(amount);
    
    POSTCONDITION(from.balance() >= 0, "overdraft");
}
```

## 4. Boost.Contract

Full Design-by-Contract support with old-value capture.

```cpp
#include <boost/contract.hpp>

class Stack {
public:
    void push(int x) {
        boost::contract::old_ptr<size_t> old_size = 
            BOOST_CONTRACT_OLDOF(size());
        
        boost::contract::check c = boost::contract::public_function(this)
            .precondition([&] {
                BOOST_CONTRACT_ASSERT(size() < capacity());
            })
            .postcondition([&] {
                BOOST_CONTRACT_ASSERT(size() == *old_size + 1);
                BOOST_CONTRACT_ASSERT(top() == x);
            });
        
        data_[size_++] = x;
    }
    
    void invariant() const {
        BOOST_CONTRACT_ASSERT(size_ <= capacity_);
        BOOST_CONTRACT_ASSERT(data_ != nullptr);
    }
};
```

**Pros**: Old-value capture, automatic invariant checking, inheritance support  
**Cons**: Heavy dependency, verbose syntax, compile-time cost

## 5. RAII Postcondition Checker

Ensures postconditions even on early return or exception.

```cpp
template<typename F>
class postcondition_checker {
    F check_;
    bool active_ = true;
public:
    explicit postcondition_checker(F f) : check_(std::move(f)) {}
    ~postcondition_checker() { if (active_) check_(); }
    void release() { active_ = false; }
};

template<typename F>
auto on_exit(F f) { return postcondition_checker<F>(std::move(f)); }

// Usage:
std::optional<Value> Map::find(Key k) const {
    auto ensure = on_exit([&] {
        assert(check_invariant());  // always runs
    });
    
    if (empty()) return std::nullopt;
    // ... complex logic with multiple returns ...
}
```

## 6. C++20 Contracts (Deferred)

The `[[expects:]]` and `[[ensures:]]` attributes were removed from C++20. If/when they return:

```cpp
// Proposed syntax (not currently standard)
int sqrt(int x) 
    [[expects: x >= 0]]
    [[ensures r: r >= 0 && r * r <= x]];
```

Currently use one of the above alternatives.

## Selection Guide

| Mechanism | Dependencies | Overhead | Old-values | Recommendation |
|-----------|--------------|----------|------------|----------------|
| `assert()` | None | Zero (release) | No | Default choice |
| GSL | gsl-lite or MS GSL | Configurable | No | Modern codebases |
| Custom macros | None | Configurable | No | Large projects |
| Boost.Contract | Boost | Moderate | Yes | Critical systems |
| RAII checker | None | Minimal | Capturable | Exception-safe code |
