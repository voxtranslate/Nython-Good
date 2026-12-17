#pragma once
#include <cstdint>
#include <string>
#include <iostream>
#include <sstream>
#include <mutex>
#include <unordered_set>

namespace nython::lexer {

// A file name interned in a process-wide table (round 88): every token
// carries its source's file name, and a std::string there was copied with
// each token - an allocation per copy once the name is longer than the
// string's inline buffer (15 bytes), as every absolute path is. The table is
// never freed (a pointer into it stays valid for the process) and guarded
// for threads; the lexer copies a pointer. It reads as the std::string it
// names (conversion, the string's own members, comparisons, <<).
class FileName {
    const std::string* p_;
    static const std::string* intern(const std::string& s) {
        static std::mutex mu;
        static auto* table = new std::unordered_set<std::string>();   // never freed
        std::lock_guard<std::mutex> lock(mu);
        return &*table->insert(s).first;   // element addresses survive rehashing
    }
    static const std::string* stdin_name() {
        static const std::string* p = intern("stdin");
        return p;
    }
public:
    FileName() : p_(stdin_name()) {}
    FileName(const std::string& s) : p_(intern(s)) {}
    FileName(const char* s) : p_(intern(std::string(s ? s : ""))) {}
    FileName(const FileName&) = default;
    FileName& operator=(const FileName&) = default;
    FileName& operator=(const std::string& s) { p_ = intern(s); return *this; }
    FileName& operator=(const char* s) { p_ = intern(std::string(s ? s : "")); return *this; }

    const std::string& str() const { return *p_; }
    operator const std::string&() const { return *p_; }
    const char* c_str() const { return p_->c_str(); }
    const char* data() const { return p_->data(); }
    size_t size() const { return p_->size(); }
    size_t length() const { return p_->size(); }
    bool empty() const { return p_->empty(); }
    template <typename... A> int compare(A&&... a) const { return p_->compare(std::forward<A>(a)...); }
    template <typename... A> size_t find(A&&... a) const { return p_->find(std::forward<A>(a)...); }
    template <typename... A> size_t rfind(A&&... a) const { return p_->rfind(std::forward<A>(a)...); }
    std::string substr(size_t pos = 0, size_t n = std::string::npos) const { return p_->substr(pos, n); }

    // interned: one string per name, so equal names are one pointer
    friend bool operator==(const FileName& a, const FileName& b) { return a.p_ == b.p_; }
    friend bool operator!=(const FileName& a, const FileName& b) { return a.p_ != b.p_; }
    friend bool operator==(const FileName& a, const std::string& b) { return *a.p_ == b; }
    friend bool operator==(const std::string& a, const FileName& b) { return a == *b.p_; }
    friend bool operator!=(const FileName& a, const std::string& b) { return *a.p_ != b; }
    friend bool operator!=(const std::string& a, const FileName& b) { return a != *b.p_; }
    friend bool operator==(const FileName& a, const char* b) { return *a.p_ == b; }
    friend bool operator!=(const FileName& a, const char* b) { return *a.p_ != b; }
    friend std::string operator+(const FileName& a, const std::string& b) { return *a.p_ + b; }
    friend std::string operator+(const std::string& a, const FileName& b) { return a + *b.p_; }
    friend std::string operator+(const FileName& a, const char* b) { return *a.p_ + b; }
    friend std::string operator+(const char* a, const FileName& b) { return a + *b.p_; }
    friend std::string operator+(const FileName& a, char b) { return *a.p_ + b; }
    friend std::ostream& operator<<(std::ostream& os, const FileName& f) { return os << *f.p_; }
};

struct Location {

    uint32_t row         = 1;
    uint32_t column      = 1;
    FileName filename{};             // "stdin" (round 88: interned)

    Location() = default;

    Location(uint32_t r, uint32_t c, const std::string& fname)
        : row{r}, column{c}, filename{fname} {}

    Location(uint32_t r, uint32_t c, const FileName& fname)
        : row{r}, column{c}, filename{fname} {}

    explicit Location(const std::string& fname)
        : row{1}, column{1}, filename{fname} {}

    Location(const Location&) = default;
    Location(Location&&) noexcept = default;
    Location& operator=(const Location&) = default;
    Location& operator=(Location&&) noexcept = default;
    ~Location() = default;

    void reset(uint32_t new_row = 1, uint32_t new_column = 1) {
        row    = new_row;
        column = new_column;
    }

    bool operator==(const Location& other) const = default;

    bool operator<(const Location& other) const {
        if (row != other.row) return row < other.row;
        return column < other.column;
    }

    friend std::ostream& operator<<(std::ostream& os, const Location& location) {
        location.write_to_stream(os);
        return os;
    }

    void write_to_stream(std::ostream& stream) const {
        stream << "In file: " << filename << " in row(" << row << ") and column(" << column << ")";
    }

    [[nodiscard]] std::string toString() const {
        std::ostringstream os;
        write_to_stream(os);
        return os.str();
    }

    explicit operator std::string() const {
        return toString();
    }
};

}
