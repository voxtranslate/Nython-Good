#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wshadow"
#include "Util.hpp"
#include "Lexer.hpp"
#include "Except.hpp"
// fmt provided by Definitions.hpp
#include "PrettyPrinter.hpp"
#include "DynamicLang.hpp"
#include "NyUniNames.hpp"
#include "NyUniData.hpp"   // PEP 3131 identifiers (round 84)
#include "NyScope.hpp"     // lexer_python (round 86)
#include "NyPySyntaxErr.hpp"   // CPython 3.12's front end (round 88)
#include "NyRuntime.hpp"       // stdlib_dirs (round 88: the trusted library)
#include <algorithm>
#include <cstdlib>
#include <cstdio>
#include <sstream>
// ^ explicit: libstdc++ supplies these transitively, MinGW does not.

using namespace nython::utils;
using nython::lexer::Location;
using nython::exception::UnexpectedCharError;

namespace nython::lexer {

static char const *level[] = {"Information", "Warning", "Error"};

std::map<TokenType,std::string> Warnings = {
    {TokenType::NotMultipleOfFourIndentError,"NotMultipleOfFourIndentError"},
	{TokenType::MixedIndentError,"MixedIndentError"},
	{TokenType::IndentationError,"IndentationError"},
	{TokenType::DedentationError,"DedentationError"},
	{TokenType::LineContinuationError,"LineContinuationError"},
	{TokenType::UnterminatedStringError,"UnterminatedStringError"},
};

std::map<TokenType,std::string> TokenTypeNames = {
	{TokenType::End,"End"},{TokenType::NewLine,"NewLine"},{TokenType::Indent,"Indent"},{TokenType::Dedent,"Dedent"},{TokenType::Comment,"Comment"},
	{TokenType::Identifier,"Identifier"},{TokenType::Float,"Float"},{TokenType::Integer,"Integer"},{TokenType::Hex,"Hex"},{TokenType::Oct,"Oct"},{TokenType::Binary,"Binary"},
	{TokenType::Complex,"Complex"},{TokenType::String,"String"},{TokenType::Bytes,"Bytes"},{TokenType::True,"True"},{TokenType::False,"False"},{TokenType::None,"None"},{TokenType::Not,"Not"},{TokenType::And,"And"},
	{TokenType::Or,"Or"},{TokenType::Xor,"Xor"},{TokenType::Class,"Class"},{TokenType::Abstract,"Abstract"},{TokenType::Continue,"Continue"},{TokenType::If,"If"},{TokenType::Else,"Else"},{TokenType::ElseIf,"ElseIf"},{TokenType::For,"For"},{TokenType::Default,"Default"},{TokenType::Do,"Do"},{TokenType::Extends,"Extends"},{TokenType::Finally,"Finally"},{TokenType::Final,"Final"},{TokenType::Implements,"Implements"},{TokenType::Import,"Import"},
	{TokenType::In,"In"},{TokenType::Pass,"Pass"},{TokenType::Instanceof,"Instanceof"},{TokenType::Subclassof,"Subclassof"},{TokenType::Parentof,"Parentof"},{TokenType::Interface,"Interface"},{TokenType::Package,"Package"},
	{TokenType::NameSpace,"NameSpace"},{TokenType::Private,"Private"},{TokenType::Protected,"Protected"},{TokenType::Public,"Public"},{TokenType::Return,"Return"},{TokenType::Static,"Static"},
	{TokenType::Super,"Super"},{TokenType::Switch,"Switch"},{TokenType::This,"This"},{TokenType::Self,"Self"},{TokenType::Raise,"Raise"},{TokenType::Try,"Try"},
	{TokenType::While,"While"},{TokenType::Def,"Def"},{TokenType::Function,"Function"},{TokenType::Break,"Break"},{TokenType::With,"With"},
	{TokenType::As,"As"},{TokenType::Assert,"Assert"},{TokenType::Lambda,"Lambda"},{TokenType::Case,"Case"},{TokenType::Use,"Use"},
	{TokenType::Enum,"Enum"},{TokenType::Except,"Except"},{TokenType::Print,"Print"},{TokenType::Yield,"Yield"},{TokenType::Is,"Is"},
	{TokenType::From,"From"},{TokenType::Unless,"Unless"},{TokenType::Repeat,"Repeat"},{TokenType::Until,"Until"},{TokenType::Loop,"Loop"},
	{TokenType::Delete,"Delete"},{TokenType::Sizeof,"Sizeof"},{TokenType::Typeof,"Typeof"},{TokenType::Global,"Global"},
	{TokenType::Execute,"Execute"},{TokenType::Ellipsis,"Ellipsis"},{TokenType::Add,"Add"},{TokenType::Sub,"Sub"},{TokenType::Mul,"Mul"},
	{TokenType::Div,"Div"},{TokenType::RevDiv,"RevDiv"},{TokenType::Exp,"Exp"},{TokenType::Mod,"Mod"},{TokenType::DoubleAdd,"DoubleAdd"},
	{TokenType::DoubleSub,"DoubleSub"},{TokenType::Not,"Not"},{TokenType::BinOr,"BinOr"},{TokenType::BinXor,"BinXor"},{TokenType::BinAnd,"BinAnd"},
	{TokenType::Complement,"Complement"},{TokenType::Shift,"Shift"},{TokenType::ShiftLeft,"ShiftLeft"},
	{TokenType::ShiftRight,"ShiftRight"},{TokenType::Equal,"Equal"},{TokenType::NotEqual,"NotEqual"},{TokenType::DeepEqual,"DeepEqual"},
	{TokenType::NotDeepEqual,"NotDeepEqual"},{TokenType::GreatEqual,"GreatEqual"},{TokenType::LessEqual,"LessEqual"},
	{TokenType::Great,"Great"},{TokenType::Less,"Less"},{TokenType::Interval,"Interval"},{TokenType::Assign,"Assign"},{TokenType::AddAssign,"AddAssign"},
	{TokenType::SubAssign,"SubAssign"},{TokenType::MulAssign,"MulAssign"},{TokenType::DivAssign,"DivAssign"},{TokenType::ExpAssign,"ExpAssign"},
	{TokenType::ModAssign,"ModAssign"},{TokenType::RevDivAssign,"RevDivAssign"},{TokenType::AndAssign,"AndAssign"},{TokenType::OrAssign,"OrAssign"},
	{TokenType::XorAssign,"XorAssign"},{TokenType::BinOrAssign,"BinOrAssign"},{TokenType::BinXorAssign,"BinXorAssign"},
	{TokenType::BinAndAssign,"BinAndAssign"},{TokenType::ComplementAssign,"ComplementAssign"},{TokenType::ShiftAssign,"ShiftAssign"},
	{TokenType::ShiftLeftAssign,"ShiftLeftAssign"},{TokenType::ShiftRightAssign,"ShiftRightAssign"},{TokenType::BraceOpen,"BraceOpen"},
	{TokenType::BraceClose,"BraceClose"},{TokenType::Comma,"Comma"},{TokenType::Colon,"Colon"},{TokenType::Dot,"Dot"},{TokenType::SemiColon,"SemiColon"},
	{TokenType::BracketOpen,"BracketOpen"},{TokenType::BracketClose,"BracketClose"},{TokenType::ParenOpen,"ParenOpen"},{TokenType::Regex,"Regex"},{TokenType::New,"New"},{TokenType::Struct,"Struct"},
	{TokenType::ParenClose,"ParenClose"},{TokenType::At,"At"},{TokenType::RightArrow,"RightArrow"},{TokenType::LeftArrow,"LeftArrow"},{TokenType::Var,"Var"},{TokenType::Block,"Block"},
	{TokenType::Const,"Const"},{TokenType::Let,"Let"},{TokenType::Undefined,"Undefined"},{TokenType::Ref,"Ref"},{TokenType::QuestionMark,"QuestionMark"},{TokenType::Comment,"Comment"},
	{TokenType::NullCoalesce,"NullCoalesce"},{TokenType::NullCoalesceAssign,"NullCoalesceAssign"},{TokenType::OptDot,"OptDot"},{TokenType::OptBracket,"OptBracket"},
	{TokenType::MatMulAssign,"MatMulAssign"}
};

static const TokenDef KeywordTokens[] = {
	TokenDef(TokenType::False,std::string("false"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::None, std::string("none"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Undefined, std::string("undefined"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::True, std::string("true"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Not, std::string("not"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Or, std::string("or"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::And, std::string("and"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Xor, std::string("xor"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Block, std::string("block"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Class, std::string("class"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Interface, std::string("interface"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Package, std::string("package"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::NameSpace, std::string("namespace"), TokenKind::Name, TokenClass::Keyword),
	// `module` was not a keyword at all (distinct from import/namespace/
	// package) - a second spelling for `namespace`, the closest existing
	// concept, rather than a fourth parallel grouping construct.
	TokenDef(TokenType::NameSpace, std::string("module"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Enum, std::string("enum"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Use, std::string("use"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Abstract, std::string("abstract"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Continue, std::string("continue"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::If, std::string("if"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Else, std::string("else"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::ElseIf, std::string("elif"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::For, std::string("for"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Default, std::string("default"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Do, std::string("do"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Then, std::string("then"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Extends, std::string("extends"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Inherits, std::string("inherits"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Implements, std::string("implements"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Finally, std::string("finally"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Final, std::string("final"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Import, std::string("import"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::In, std::string("in"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Pass, std::string("pass"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Instanceof, std::string("instanceof"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Subclassof, std::string("subclassof"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Parentof, std::string("parentof"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Public, std::string("public"), TokenKind::Modifier, TokenClass::Keyword),
	TokenDef(TokenType::Private, std::string("private"), TokenKind::Modifier, TokenClass::Keyword),
	TokenDef(TokenType::Protected, std::string("protected"), TokenKind::Modifier, TokenClass::Keyword),
	TokenDef(TokenType::Static, std::string("static"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Return, std::string("return"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Super, std::string("super"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Switch, std::string("switch"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Switch, std::string("match"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Async, std::string("async"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Await, std::string("await"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::This, std::string("this"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Self, std::string("self"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Raise, std::string("raise"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Try, std::string("try"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::While, std::string("while"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Def, std::string("def"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Function, std::string("function"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Break, std::string("break"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::With, std::string("with"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::As, std::string("as"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Assert, std::string("assert"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Lambda, std::string("lambda"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Case, std::string("case"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Except, std::string("except"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Print, std::string("print"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Yield, std::string("yield"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Is, std::string("is"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::From, std::string("from"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Unless, std::string("unless"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Repeat, std::string("repeat"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Until, std::string("until"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Loop, std::string("loop"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Delete, std::string("delete"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Delete, std::string("del"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Sizeof, std::string("sizeof"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Typeof, std::string("typeof"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Global, std::string("global"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Execute, std::string("execute"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Var, std::string("var"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Const, std::string("const"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Let, std::string("let"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Ref, std::string("ref"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::Equals,std::string("equals"), TokenKind::Equal, TokenClass::Keyword),
	TokenDef(TokenType::Pass,std::string("pass"), TokenKind::Pass, TokenClass::Keyword),
	TokenDef(TokenType::EndBlock,std::string("end"), TokenKind::EndBlock, TokenClass::Keyword),
	TokenDef(TokenType::Fun,std::string("fun"), TokenKind::Fun, TokenClass::Keyword),
	TokenDef(TokenType::Fn,std::string("fn"), TokenKind::Fn, TokenClass::Keyword),
	TokenDef(TokenType::Fn,std::string("func"), TokenKind::Fn, TokenClass::Keyword),
	TokenDef(TokenType::New,std::string("new"), TokenKind::Fn, TokenClass::Keyword),
	TokenDef(TokenType::Struct,std::string("struct"), TokenKind::Fn, TokenClass::Keyword),
	// ── Multi-paradigm aliases ──────────────────────────────────────────────
	// JS/C++ "throw" is an alias for Python/Nython "raise"
	TokenDef(TokenType::Raise,std::string("throw"), TokenKind::Name, TokenClass::Keyword),
	// ...and "catch" for "except", so the JS/C++ spelling of the whole
	// construct works. Without this, `throw` parsed but `catch` did not, so
	// try/throw/catch — the form the alias above invites — was a syntax error.
	TokenDef(TokenType::Except,std::string("catch"), TokenKind::Name, TokenClass::Keyword),
	// JS/C "null" is an alias for Nython/Python "none"
	TokenDef(TokenType::None,std::string("null"), TokenKind::Name, TokenClass::Keyword),
	// Python's capitalised spellings. `True` used to be an ordinary (undefined)
	// name reading none, so a Python-style `while True:` never ran and
	// `return True` returned a falsy value.
	TokenDef(TokenType::True,std::string("True"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::False,std::string("False"), TokenKind::Name, TokenClass::Keyword),
	TokenDef(TokenType::None,std::string("None"), TokenKind::Name, TokenClass::Keyword),
	// Lua "elseif" as alias for "elif"
	TokenDef(TokenType::ElseIf,std::string("elseif"), TokenKind::Name, TokenClass::Keyword)
};

TokenDef DelimTokens[] = {
	TokenDef(TokenType::BraceOpen, std::string("{"), TokenKind::LeftBrace, TokenClass::Delimiter),
	TokenDef(TokenType::BraceClose, std::string("}"), TokenKind::RightBrace, TokenClass::Delimiter),
	TokenDef(TokenType::Comma, std::string(","), TokenKind::Comma, TokenClass::Delimiter),
	TokenDef(TokenType::Colon, std::string(":"), TokenKind::Colon, TokenClass::Delimiter),
	TokenDef(TokenType::ColonIn, std::string(":>"), TokenKind::ColonIn, TokenClass::Delimiter),
	TokenDef(TokenType::InColon, std::string("<:"), TokenKind::InColon, TokenClass::Delimiter),
	TokenDef(TokenType::Dot, std::string("."), TokenKind::Dot, TokenClass::Delimiter),
	TokenDef(TokenType::SemiColon, std::string(";"), TokenKind::SemiColon, TokenClass::Delimiter),
	TokenDef(TokenType::BracketOpen, std::string("["), TokenKind::LeftBracket, TokenClass::Delimiter),
	TokenDef(TokenType::BracketClose, std::string("]"), TokenKind::RightBracket, TokenClass::Delimiter),
	TokenDef(TokenType::ParenOpen, std::string("("), TokenKind::LeftParen, TokenClass::Delimiter),
	TokenDef(TokenType::ParenClose, std::string(")"), TokenKind::RightParen, TokenClass::Delimiter)
};

TokenDef OpTokens[] = {

	/// level 4
	TokenDef(TokenType::ShiftAssign     , std::string(">>>=") , TokenKind::ShiftEqual     , TokenClass::Assignment),
	/// level 3
	TokenDef(TokenType::Ellipsis        , std::string("...")  , TokenKind::Ellipsis       , TokenClass::Operator),
	TokenDef(TokenType::Shift           , std::string(">>>")  , TokenKind::Shift	      , TokenClass::Operator),
	TokenDef(TokenType::DeepEqual       , std::string("===")  , TokenKind::DeepEqual      , TokenClass::Relational),
	TokenDef(TokenType::NotDeepEqual    , std::string("!==")  , TokenKind::NotDeepEqual   , TokenClass::Relational),
	TokenDef(TokenType::ExpAssign       , std::string("**=")  , TokenKind::DoubleStarEqual, TokenClass::Assignment),
	TokenDef(TokenType::AndAssign       , std::string("&&=")  , TokenKind::AndEqual       , TokenClass::Assignment),
	TokenDef(TokenType::OrAssign        , std::string("||=")  , TokenKind::OrEqual        , TokenClass::Assignment),
	TokenDef(TokenType::XorAssign       , std::string("^^=")  , TokenKind::XorEqual       , TokenClass::Assignment),
	TokenDef(TokenType::ShiftLeftAssign , std::string("<<=")  , TokenKind::LeftShiftEqual , TokenClass::Assignment),
	TokenDef(TokenType::ShiftRightAssign, std::string(">>=")  , TokenKind::RightShiftEqual, TokenClass::Assignment),
	/// level 2
	TokenDef(TokenType::Interval        , std::string("..")   , TokenKind::Interval       , TokenClass::Operator),
	TokenDef(TokenType::Exp	            , std::string("**")   , TokenKind::DoubleStar     , TokenClass::Operator),
	TokenDef(TokenType::DoubleAdd       , std::string("++")   , TokenKind::Percent	      , TokenClass::Operator),
	TokenDef(TokenType::DoubleSub       , std::string("--")   , TokenKind::Percent	      , TokenClass::Operator),
	TokenDef(TokenType::And 	        , std::string("&&")   , TokenKind::And		      , TokenClass::Operator),
	TokenDef(TokenType::Or  	        , std::string("||")   , TokenKind::Or 		      , TokenClass::Operator),
	TokenDef(TokenType::Xor 	        , std::string("^^")   , TokenKind::Xor		      , TokenClass::Operator),
	TokenDef(TokenType::ShiftLeft       , std::string("<<")   , TokenKind::LeftShift      , TokenClass::Operator),
	TokenDef(TokenType::ShiftRight      , std::string(">>")   , TokenKind::RightShift     , TokenClass::Operator),
	TokenDef(TokenType::GreatEqual      , std::string(">=")   , TokenKind::GreaterEqual   , TokenClass::Relational),
	TokenDef(TokenType::LessEqual       , std::string("<=")   , TokenKind::LessEqual      , TokenClass::Relational),
	TokenDef(TokenType::Equal	        , std::string("==")   , TokenKind::Equal          , TokenClass::Relational),
	TokenDef(TokenType::NotEqual        , std::string("!=")   , TokenKind::NotEqual       , TokenClass::Relational),
	TokenDef(TokenType::AddAssign       , std::string("+=")   , TokenKind::PlusEqual      , TokenClass::Assignment),
	TokenDef(TokenType::SubAssign       , std::string("-=")   , TokenKind::MinusEqual     , TokenClass::Assignment),
	TokenDef(TokenType::MulAssign       , std::string("*=")   , TokenKind::StarEqual      , TokenClass::Assignment),
	TokenDef(TokenType::DivAssign       , std::string("/=")   , TokenKind::SlashEqual     , TokenClass::Assignment),
	TokenDef(TokenType::RevDivAssign    , std::string("\\=")  , TokenKind::AntiSlashEqual , TokenClass::Assignment),
	TokenDef(TokenType::ModAssign       , std::string("%=")   , TokenKind::PercentEqual   , TokenClass::Assignment),
	TokenDef(TokenType::ComplementAssign, std::string("~=")   , TokenKind::TildeEqual     , TokenClass::Assignment),
	TokenDef(TokenType::BinAndAssign    , std::string("&=")   , TokenKind::BinAndEqual    , TokenClass::Assignment),
	TokenDef(TokenType::BinOrAssign     , std::string("|=")   , TokenKind::BinOrEqual     , TokenClass::Assignment),
	TokenDef(TokenType::BinXorAssign    , std::string("^=")   , TokenKind::BinXorEqual    , TokenClass::Assignment),
	TokenDef(TokenType::RightArrow      , std::string("->")   , TokenKind::RightArrow     , TokenClass::Operator),
	TokenDef(TokenType::LeftArrow       , std::string("<-")   , TokenKind::LeftArrow      , TokenClass::Operator),
	/// level one
	TokenDef(TokenType::BinAnd	        , std::string("&")    , TokenKind::BinAnd	      , TokenClass::Operator),
	TokenDef(TokenType::BinOr	        , std::string("|")    , TokenKind::BinOr 	      , TokenClass::Operator),
	TokenDef(TokenType::BinXor	        , std::string("^")    , TokenKind::BinXor  	      , TokenClass::Operator),
	TokenDef(TokenType::Complement      , std::string("~")    , TokenKind::Tilde	      , TokenClass::Operator),
	TokenDef(TokenType::Mod	            , std::string("%")    , TokenKind::Percent	      , TokenClass::Operator),
	TokenDef(TokenType::Add	            , std::string("+")    , TokenKind::Plus		      , TokenClass::Operator),
	TokenDef(TokenType::Sub	            , std::string("-")    , TokenKind::Minus	      , TokenClass::Operator),
	TokenDef(TokenType::Mul	            , std::string("*")    , TokenKind::Star		      , TokenClass::Operator),
	TokenDef(TokenType::Div	            , std::string("/")    , TokenKind::Slash	      , TokenClass::Operator),
	TokenDef(TokenType::RevDiv          , std::string("\\")   , TokenKind::AntiSlash      , TokenClass::Operator),
	TokenDef(TokenType::At              , std::string("@")    , TokenKind::At             , TokenClass::Operator),
	TokenDef(TokenType::Not	            , std::string("!")    , TokenKind::Not		      , TokenClass::Relational),
	TokenDef(TokenType::Great           , std::string(">")    , TokenKind::Greater        , TokenClass::Relational),
	TokenDef(TokenType::Less            , std::string("<")    , TokenKind::Less			  , TokenClass::Relational),
	TokenDef(TokenType::Assign		    , std::string("=")	  , TokenKind::Assign         , TokenClass::Assignment),
};

inline ConstArray<TokenDef const> Ops() {
	return { OpTokens };
}

inline ConstArray<TokenDef const> Delims() {
	return { DelimTokens };
}

inline ConstArray<TokenDef const> Keywords() {
	return { KeywordTokens };
}

std::vector<std::string> keyword_spellings() {
	std::vector<std::string> out;
	for (auto& k : KeywordTokens) out.push_back(k.value);
	return out;
}

// round 86: the keywords that are names in Python-language source -
// Nython's literal spellings and `elseif` (Lexer::python_names); round 87:
// `this` too (Nython's self in a method: re/_parser.py's `this = self.next`
// returned the Tokenizer on the VM)
static bool is_nython_literal_word(const std::string& w) {
	switch (w.size()) {
		case 4: return w == "true" || w == "none" || w == "null" || w == "this";
		case 5: return w == "false";
		case 6: return w == "elseif";
		case 9: return w == "undefined";
		default: return false;
	}
}

inline bool is_ident_char(char c, bool first = false) {
	unsigned char uc = static_cast<unsigned char>(c);
	// Accept ASCII letters, underscore
	if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_') return true;
	// Accept digits (not as first char)
	if (!first && (c >= '0' && c <= '9')) return true;
	// Accept UTF-8 multi-byte sequences (emoji, CJK, Greek, etc.)
	// Any byte >= 0x80 is part of a UTF-8 multi-byte character
	if (uc >= 0x80) return true;
	// Accept $ for JS-style identifiers
	if (c == '$') return true;
	return false;
}

inline bool is_digit(char c) {
	return (c >= '0' && c <= '9');
}

inline bool is_hex(char c) {
	return is_digit(c)
		|| (c >= 'A' && c <= 'F')
		|| (c >= 'a' && c <= 'f');
}

inline char hex2num(char c) {
        if(!is_hex(c)) {
            return '\xff';
        }
        if(c >= '0' && c <= '9') {
            return c - '0';
        }
        c = tolower(c);
        return (c - 'a') + 10;
}

inline bool is_number(char c0, char c1, char c2) {
	return is_digit(c0)
		|| (c0 == '.' && is_digit(c1))
		|| (c0 == '-' && is_digit(c1))
		|| (c0 == '-' && c1 == '.' && is_digit(c2));
}

inline std::string lexerInfoLevel(LexerInfoLevel info) {
    return level[int(info)];
}

Lexer::Lexer(SourceCode& source): source{source}, token{}, logger{} {
}

Lexer::~Lexer() {
}

bool Lexer::empty() {
    return tokens.empty();
}

void Lexer::reset() {
    reset_token();
    source.reset(0);
    first_indet_char         = 0;
    level_                   = 0;
    tab                      = TabSize;
    errors                   = 0;
    warnings                 = 0;
    indent                   = 0;
    current                  = 0;
    indent_stack             = {};
    tokens                   = {};
    info                     = {};
}

void Lexer::unexpectedChar() {
    Location location(source.location.row, source.location.column, source.fileName());
    logger << Log(
        LogType::error,
        "Unexpected Token Error",
        source.location.row,
        source.location.column
    );
    throw UnexpectedCharError(location, std::to_string(source.current_char));
}

// round 82: the accessors return the token in place; the empty list's
// stand-in is a default token
static const Token& no_token() { static const Token t; return t; }

const Token& Lexer::next() {
    // Past the last token (the End token pushed by tokenize()): keep
    // returning that End token rather than a default-constructed Token,
    // whose Location{} is (1,1,"stdin"). A default-constructed token has no
    // relation to the file being parsed, so an unterminated construct at
    // EOF reported "stdin:1:1" instead of the real end-of-file position.
    if(current>=int(tokens.size())) return tokens.empty() ? no_token() : tokens.back();
    return tokens[current++];
}

const Token& Lexer::prev() {
    if(current <= 0) return tokens.empty() ? no_token() : tokens.front();
    return tokens[current-1];
}

const Token& Lexer::curr_edge() {
    if(current < 0) return tokens.empty() ? no_token() : tokens.front();
    if(current>=int(tokens.size())) return tokens.empty() ? no_token() : tokens.back();
    return tokens[current];
}

const Token& Lexer::peek(int i) {
    if(current + i >= int(tokens.size()) || current + i < 0 ) {
        fmt::print("index out out range with value : {}\n", current + i);
        std::stringstream msg;
        msg << "index out out range with value : " << (current + i);
        throw std::runtime_error(msg.str());
    }
    return tokens[current + i];
}

std::string Lexer::code() {
    return source.sourceCode();
}

std::string Lexer::fileName() {
    return source.fileName();
}

void Lexer::reset_token() {
    source.location.reset(source.location.row, source.location.column);
    token_start = source.location;
    token_start_off = source.getCurrent();   // round 83: where its bytes start (make_token's end)
    // round 82: in place (a Token was made and moved in for each token read)
    token.ident = TokenIdent(TokenType::Invalid, TokenKind::Invalid, TokenClass::Invalid);
    token.value.assign("invalid");
    token._location = source.location;
}

bool Lexer::isKeyWord(const std::string word) {
    for(const auto& kw:Keywords()) {   // round 82: by reference (a TokenDef - a string - was copied per keyword)
        if((kw.value.size() == word.size())&&(kw.value.c_str() == word)) {
            return true;
        }
    }
    return false;
}

bool Lexer::isOperator(const std::string word) {
    for(const auto& op:Ops()) {   // round 82
        if((op.value.size() == word.size())&&(op.value.c_str() == word)) {
            return true;
        }
    }
    return false;
}

bool Lexer::isSeparator(const std::string word) {
    for(const auto& d:Delims()) {   // round 82
        if((d.value.size() == word.size())&&(d.value.c_str() == word)) {
            return true;
        }
    }
    return false;
}

bool Lexer::isIdentifier(const std::string word) {
    bool ok = word.size()&&(is_ident_char(word[0],true)||word[0]=='$');
    for(unsigned i = 1;i<word.size();i++) {
        if(!is_ident_char(word[i])) return false;
    }
    return ok;
}

bool Lexer::is_ident_start(char cp) {
  return Lexer::is_alpha(cp) || cp == '_' || cp == '$';
}

bool Lexer::is_ident_part(char cp) {
  return Lexer::is_ident_start(cp) || Lexer::is_numeric(cp);
}

bool Lexer::is_alpha(char cp) {
  return Lexer::is_alpha_lowercase(cp) || Lexer::is_alpha_uppercase(cp);
}

bool Lexer::is_alpha_lowercase(char cp) {
  return (cp >= 0x41 && cp <= 0x5a);
}

bool Lexer::is_alpha_uppercase(char cp) {
  return (cp >= 0x61 && cp <= 0x7a);
}

bool Lexer::is_numeric(char cp) {
  return (cp >= 0x30 && cp <= 0x39);
}

bool Lexer::is_hex(char cp) {
  return Lexer::is_numeric(cp) || (cp >= 0x41 && cp <= 0x46) || (cp >= 0x61 && cp <= 0x66);
}

bool Lexer::is_octal(char cp) {
  return (cp >= 0x30 && cp <= 0x37);
}

bool Lexer::is_binary(char cp) {
  return (cp >= 0x30 && cp <= 0x31);
}

Token& Lexer::make_token(TokenIdent ident) {
	this->token.ident     = ident;
	// A token is located where it starts. The column used to be reset to 1
	// for every token, so every error said column 2. A token that spans
	// lines - a newline - keeps the position where it ends: statement line
	// numbers are taken from those rows.
	// round 83: a string literal that spans lines (triple-quoted) is located
	// where it starts, as CPython has it - a docstring's or a multi-line
	// string statement's line is its first one (it was the last); and every
	// token records where it ends (end_row/end_col, just past its last
	// character), for lib/ast.ny's end positions.
	this->token._location = source.location;
	// the end: the token's start advanced over its bytes (source.location
	// itself can be off after a newline was read and put back)
	{
	    uint32_t r = token_start.row, c = token_start.column;
	    int cur = source.getCurrent();
	    for (int k = token_start_off; k < cur; k++) {
	        unsigned char ch = (unsigned char)source.peek_char(k - cur);
	        if (ch == '\n') { r++; c = 1; }
	        else if ((ch & 0xC0) != 0x80) c++;
	    }
	    this->token.end_row = r;
	    this->token.end_col = c;
	}
	if (token_start.row == source.location.row)
	    this->token._location.column = token_start.column;
	else if (ident.id() == TokenType::String || ident.id() == TokenType::Bytes) {
	    this->token._location.row = token_start.row;
	    this->token._location.column = token_start.column;
	}
	return this->token;
}

Token& Lexer::make_token(TokenType id, TokenKind kind, TokenClass cls) {
	make_token({ id, kind, cls });
	return this->token;
}

void Lexer::dump() {
    fmt::print("{}\n", toString());
}

std::string Lexer::toString() {
    PrettyPrinter p;
    std::string str;
    p.print("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n",&str);
    p.print("<Tokens>\n",&str);
    p.indentRight();
    for(Token t:tokens) {
        str += t.writeToString(p);
    }
    p.indentLeft();
    p.print("</Tokens>",&str);
    return str;
}

inline std::vector<Token> optimize(std::vector<Token> tk) {
	std::vector<Token> ret;
	ret.reserve(tk.size());   // round 82
	int nb = (int)tk.size();
	int paren_depth = 0;
	int paren_indent_delta = 0;

	for(auto i = 0; i < nb; ) {
        // Guard all tk[i+1] accesses with bounds check
        while(i < nb-1 && tk[i].type()==TokenType::NewLine && tk[i+1].type()==TokenType::NewLine) i++;
        // Adjacent string literals are one string, as in Python: 'a' 'b'
        // == 'ab', and inside brackets across lines too. The joined token
        // used to be built and dropped, so 'a' 'b' 'c' read as 'c' and a
        // literal continued on the next line inside parentheses was a
        // syntax error. Line breaks skipped inside brackets keep their
        // indentation bookkeeping (paren_indent_delta).
        // round 79: f-strings join the run too ("a" f"{x}", f"{x}" f"{y}",
        // Python's implicit concatenation): an f-string is the token `f`
        // then its text, so a run holding one becomes one f-string, the
        // braces of its plain pieces doubled so that they stay literal.
        auto f_at = [&](int k) {
            return k + 1 < nb && tk[k].type()==TokenType::Identifier && tk[k].value=="f"
                && tk[k+1].type()==TokenType::String;
        };
        if(tk[i].type()==TokenType::String || f_at(i)) {
            int first_str = f_at(i) ? i + 1 : i;
            int f_tok = f_at(i) ? i : -1;
            Token token = tk[first_str];
            std::vector<std::pair<bool, std::string>> parts{{f_tok >= 0, tk[first_str].value}};
            int j = first_str + 1, last = first_str, d = 0, d_last = 0;
            while(j < nb) {
                TokenType t = tk[j].type();
                if(paren_depth > 0 && (t==TokenType::NewLine || t==TokenType::Indent || t==TokenType::Dedent)) {
                    if(t==TokenType::Indent) d++;
                    else if(t==TokenType::Dedent) d--;
                    j++;
                    continue;
                }
                if(t==TokenType::String) { parts.push_back({false, tk[j].value}); last = j; d_last = d; j++; continue; }
                if(f_at(j)) {
                    parts.push_back({true, tk[j+1].value});
                    if(f_tok < 0) f_tok = j;
                    last = j + 1; d_last = d; j += 2;
                    continue;
                }
                break;
            }
            if(last > first_str) {
                paren_indent_delta += d_last;
                token.value.clear();
                for(auto& pc : parts) {
                    if(f_tok < 0 || pc.first) { token.value += pc.second; continue; }
                    for(char c : pc.second) { token.value += c; if(c=='{' || c=='}') token.value += c; }
                }
                // round 83: the joined literal ends where its last piece
                // does, and an f-string's `f` token stands where the run
                // starts (`"a" f"{x}"` is one literal from the "a")
                token.end_row = tk[last].end_row;
                token.end_col = tk[last].end_col;
                if(f_tok >= 0) {
                    int run0 = f_at(i) ? i : first_str;
                    tk[f_tok]._location = tk[run0]._location;
                }
                if(f_tok >= 0) ret.push_back(std::move(tk[f_tok]));
                ret.push_back(std::move(token));
                i = last + 1;
                continue;
            }
        }
        if(i >= nb) break;
        // Track paren/bracket/brace depth
        if(tk[i].type()==TokenType::ParenOpen || tk[i].type()==TokenType::BracketOpen || tk[i].type()==TokenType::BraceOpen) paren_depth++;
        if(tk[i].type()==TokenType::ParenClose || tk[i].type()==TokenType::BracketClose || tk[i].type()==TokenType::BraceClose) paren_depth--;
        if(paren_depth < 0) paren_depth = 0;
        // Multiline expression support: skip whitespace tokens inside balanced parens/brackets/braces
        if(paren_depth > 0) {
            if(tk[i].type()==TokenType::NewLine) { i++; continue; }
            if(tk[i].type()==TokenType::Indent) { paren_indent_delta++; i++; continue; }
            if(tk[i].type()==TokenType::Dedent) { paren_indent_delta--; i++; continue; }
        }
        // After closing last paren, consume extra Dedent tokens to rebalance
        if(paren_depth == 0 && paren_indent_delta > 0 && tk[i].type()==TokenType::NewLine) {
            ret.push_back(std::move(tk[i++]));
            while(i < nb && paren_indent_delta > 0 && tk[i].type()==TokenType::Dedent) {
                paren_indent_delta--;
                i++;
            }
            continue;
        }
        // Absorb Dedent that matches Indent we skipped inside parens
        if(paren_depth == 0 && paren_indent_delta > 0 && tk[i].type()==TokenType::Dedent) {
            paren_indent_delta--;
            i++; continue;
        }
        // Guard tk[i+1] access before using it. A trailing comma at the end
        // of a line joins the next one only when that is indented under it:
        // `y = 3,` / `return 1,` / `i, = x` end their statement, as in
        // Python (round 77: the next line became part of the tuple).
        if(i < nb-2 && tk[i].type()==TokenType::Comma && tk[i+1].type()==TokenType::NewLine
           && tk[i+2].type()==TokenType::Indent) {
            ret.push_back(std::move(tk[i]));
            i += 2;
        } else {
            ret.push_back(std::move(tk[i++]));
        }
    }
	return ret;
}

// round 80: whether `${...}` in an ordinary quoted string literal means
// what Python means (the text) rather than Nython's interpolation: a .py
// file, or a file whose leading comment block says `# nython: module` (the
// standard library's Python modules) or `# nython: python`. Backtick
// template strings interpolate everywhere; raw strings, bytes and f-strings
// never do.
static bool python_string_mode(const std::string& file, const std::string& code) {
    if (file.size() > 3 && file.compare(file.size() - 3, 3, ".py") == 0) return true;
    size_t i = 0;
    while (i < code.size()) {
        size_t e = code.find('\n', i);
        if (e == std::string::npos) e = code.size();
        size_t b = code.find_first_not_of(" \t\r", i);
        if (b == std::string::npos || b >= e) { i = e + 1; continue; }   // a blank line
        if (code[b] != '#') break;                                       // the code starts
        size_t p = code.find("nython:", b);
        if (p != std::string::npos && p < e) {
            size_t w = code.find_first_not_of(" \t", p + 7);
            if (w != std::string::npos && w < e) {
                size_t we = w;
                while (we < e && (std::isalnum((unsigned char)code[we]) || code[we] == '_' || code[we] == '-')) we++;
                std::string word = code.substr(w, we - w);
                if (word == "module" || word == "python") return true;
            }
        }
        i = e + 1;
    }
    return false;
}

// round 88: a file's bytes as they are on disk
static bool read_file_bytes(const std::string& path, std::string& out) {
    FILE* f = std::fopen(path.c_str(), "rb");
    if (!f) return false;
    out.clear();
    char buf[65536];
    size_t n;
    while ((n = std::fread(buf, 1, sizeof buf, f)) > 0) out.append(buf, n);
    std::fclose(f);
    return true;
}
// round 88: which Python-language files CPython's front end checks
// (NY_PYFRONT): 1 (the default) every file but the installation's own
// library - tools/pyfront_libcheck.py, a sweep row, proves those pass it -
// "all" those too, "0" none (for measuring what the pass costs)
static int pyfront_mode() {
    static const int mode = [] {
        const char* v = std::getenv("NY_PYFRONT");
        if (!v || !*v) return 1;
        std::string s = v;
        return s == "all" ? 2 : s == "0" ? 0 : 1;
    }();
    return mode;
}
static std::string canonical_path(const std::string& p) {
#ifdef _WIN32
    char buf[4096];
    if (!_fullpath(buf, p.c_str(), sizeof buf)) return std::string();
    std::string s = buf;
    for (auto& c : s) c = c == '\\' ? '/' : (char)std::tolower((unsigned char)c);
    return s;
#else
    char* r = ::realpath(p.c_str(), nullptr);
    if (!r) return std::string();
    std::string s = r;
    std::free(r);
    return s;
#endif
}
// a file of the installation's standard library (nyrt::stdlib_dirs() without
// NYTHONPATH's directories; never a site-packages directory)
static bool installation_library_file(const std::string& file) {
    static const std::vector<std::string> dirs = [] {
        std::vector<std::string> user;
        if (const char* np = std::getenv("NYTHONPATH")) {
#ifdef _WIN32
            const char sep = ';';
#else
            const char sep = ':';
#endif
            std::string all = np;
            size_t a = 0;
            while (a <= all.size()) {
                size_t b = all.find(sep, a);
                if (b == std::string::npos) b = all.size();
                std::string c = canonical_path(all.substr(a, b - a));
                if (!c.empty()) user.push_back(c + "/");
                a = b + 1;
            }
        }
        std::vector<std::string> out;
        for (const std::string& d : nyrt::stdlib_dirs()) {
            std::string c = canonical_path(d);
            if (c.empty()) continue;
            c += "/";
            if (std::find(user.begin(), user.end(), c) == user.end() && std::find(out.begin(), out.end(), c) == out.end())
                out.push_back(c);
        }
        return out;
    }();
    if (dirs.empty()) return false;
    std::string f = canonical_path(file);
    if (f.empty() || f.find("/site-packages/") != std::string::npos) return false;
    for (const std::string& d : dirs)
        if (f.compare(0, d.size(), d) == 0) return true;
    return false;
}
// round 88: a PEP 263 coding declaration, in the first two lines, naming
// another encoding than UTF-8
static bool foreign_coding(const std::string& src) {
    size_t at = 0;
    for (int ln = 0; ln < 2 && at < src.size(); ln++) {
        size_t e = src.find('\n', at);
        if (e == std::string::npos) e = src.size();
        std::string l = src.substr(at, e - at);
        size_t b = l.find_first_not_of(" \t\f");
        if (b == std::string::npos || l[b] != '#') {
            if (b != std::string::npos) return false;   // code: no declaration after it
            at = e + 1;
            continue;
        }
        size_t p = l.find("coding");
        if (p != std::string::npos && p + 6 < l.size() && (l[p + 6] == ':' || l[p + 6] == '=')) {
            size_t w = l.find_first_not_of(" \t", p + 7);
            std::string enc;
            while (w != std::string::npos && w < l.size() &&
                   (std::isalnum((unsigned char)l[w]) || l[w] == '-' || l[w] == '_' || l[w] == '.'))
                enc += (char)std::tolower((unsigned char)l[w++]);
            return !(enc == "utf-8" || enc == "utf8" || enc.rfind("utf-8-", 0) == 0 || enc.rfind("utf_8", 0) == 0);
        }
        at = e + 1;
    }
    return false;
}

const std::vector<Token>& Lexer::tokenize() {   // round 82: the tokens in place (each call copied them)
    reset();
    if(source.line_number()<0) source.read();
    python_strings = force_python_strings || python_string_mode(source.fileName(), source.sourceCode());   // round 83: forced by lib/ast.ny's parse
    // round 86 (the source is copied out only for a file that may be one:
    // not for the engines' own text, "stdin")
    python_names = force_python_names;
    if (!python_names) {
        std::string fn = source.fileName();
        python_names = nython::scope::lexer_python(fn, fn == "stdin" ? std::string() : source.sourceCode());
    }
    // round 88 (part O): Python-language source is rejected exactly where
    // CPython 3.12 rejects it - its own front end runs first (NyPyFront.hpp:
    // the tokenizer, the PEG parser with its error rules, the symbol table's
    // and the compiler's checks), with the mode and flags compile() / exec()
    // / eval() / ast.parse set; Nython's parser then reads what it accepted
    // (the installation's own library files are trusted: they are proven to
    // pass - NY_PYFRONT, pyfront_mode)
    if (python_names && !no_pycheck && !nypyfront::suppressed() && pyfront_mode() != 0 &&
        !(pyfront_mode() == 1 && source.isFile() && installation_library_file(source.fileName()))) {
        // the text as CPython reads it: a file's own bytes (SourceCode trims
        // a file's leading spaces), else the text without SourceCode's NUL
        std::string src;
        bool from_file = source.isFile() && read_file_bytes(source.fileName(), src);
        if (!from_file) {
            src = source.sourceCode();
            if (!src.empty() && src.back() == '\0') src.pop_back();
        }
        bool skip = false;
        if (from_file) {
            // a file's UTF-8 byte order mark is no text (CPython's file reader)
            if (src.size() >= 3 && (unsigned char)src[0] == 0xEF && (unsigned char)src[1] == 0xBB &&
                (unsigned char)src[2] == 0xBF)
                src.erase(0, 3);
            // (a file CPython decodes by a coding declaration other than
            // UTF-8's, or with NUL bytes, is left to Nython's parser)
            skip = src.find('\0') != std::string::npos || foreign_coding(src);
        }
        nypyfront::Error err;
        nypyfront::Mode mode = nypyfront::current_mode();
        if (!skip && !nypyfront::check(src, source.fileName(), mode, nypyfront::current_flags(), &err,
                                       nypyfront::current_compile_checks()))
            throw ny_py_syntax_error(err, src, mode, true);
    }
    try {
        while (!source.isAtEnd()) { /// this->token.type() != TokenType::End
            this->read_token();
        }
    } catch (nython::exception::SyntaxError& e) {
        // Nython-language source both languages reject at this place:
        // CPython's message (round 88)
        nypyfront::Error pe;
        if (!python_names && e.py.empty() && !no_pycheck && !nypyfront::suppressed() && source.fileName() != "stdin"
            && nypyfront::common_error(source.sourceCode(), source.fileName(), (int)e.location().row,
                                       (int)e.location().column, &pe))
            throw ny_py_syntax_error(pe, source.sourceCode(), nypyfront::EXEC);
        throw;
    } catch (nython::exception::UnexpectedCharError& e) {
        nypyfront::Error pe;
        if (!python_names && !no_pycheck && !nypyfront::suppressed() && source.fileName() != "stdin"
            && nypyfront::common_error(source.sourceCode(), source.fileName(), (int)e.location().row,
                                       (int)e.location().column, &pe))
            throw ny_py_syntax_error(pe, source.sourceCode(), nypyfront::EXEC);
        throw;
    }
    int col = 0;
    ///# Close all open blocks
	while(indent_stack.size()) {
		col = indent_stack[indent_stack.size() - 1];
		indent_stack.pop_back();
		this->token.value = std::to_string(col);
		make_token(TokenType::Dedent, TokenKind::Dedent, TokenClass::Delimiter);
		tokens.push_back(token);
	}
    this->token.value = "End";
    make_token(TokenType::End, TokenKind::End, TokenClass::Eof);
    tokens.push_back(this->token);
    tokens = optimize(std::move(tokens));   // round 82: moved, not copied (twice)
    return tokens;
}

void Lexer::read_token() {
    reset_token();
    source.reset_frame();
    bool potential_keyword = true;
    // round 79: the ++ / -- at the current character sits between an operand
    // and another operand glued to it (x--y): Python's binary and unary sign
    auto glued_unary = [this]() {
        char n = this->source.peek_char(1);
        bool operand_next = std::isalnum((unsigned char)n) || n == '_' || n == '(' || n == '['
                            || n == '"' || n == '\'' || (unsigned char)n >= 0x80;
        if (!operand_next || tokens.empty()) return false;
        TokenType pt = tokens.back().type();
        return pt == TokenType::Identifier || pt == TokenType::Integer || pt == TokenType::Float
            || pt == TokenType::ParenClose || pt == TokenType::BracketClose || pt == TokenType::String;
    };
    switch(source.read_char()) {
        case '0':
        case '1':
        case '2':
        case '3':
        case '4':
        case '5':
        case '6':
        case '7':
        case '8':
        case '9': {
            this->consume_numeric();
            break;
        }
        case '"':
		case '\'':
		case '`': {
		    potential_keyword = false;
            this->consume_string(source.current_char);
		    break;
		}
        case ' ':
        case '\t': {
        	bool should_indent = (source.getCurrent() - 1 == 0 ) or (source.peek_char(-1) == '\n');
        	this->consume_whitespace(should_indent);
        }
        break;
        case '\x0c': /// Allow form feed as \n
		case '\r':
        case '\n': {
            return this->consume_newline();
        }
        break;
		case ';': {
            this->token.value = ";";
            make_token(TokenType::SemiColon,TokenKind::SemiColon,TokenClass::Delimiter);
            break;
        }
        case ',': {
            this->token.value = ",";
            make_token(TokenType::Comma,TokenKind::Comma,TokenClass::Delimiter);
            break;
        }
        case '.': {
            if (Lexer::is_numeric(this->source.peek_char())) {
                this->consume_numeric();
            }else {
                if(source.peek_char()!='.') {
                    this->token.value = '.';
                    make_token(TokenType::Dot,TokenKind::Dot,TokenClass::Delimiter);
                } else {
                    if(source.peek_char(1)!='.') {
                        source.read_char();
                        this->token.value = "..";
                        make_token(TokenType::Interval,TokenKind::Interval,TokenClass::Delimiter);
                    } else {
                        source.read_char();
                        source.read_char();
                        this->token.value = "...";
                        make_token(TokenType::Ellipsis,TokenKind::Ellipsis,TokenClass::Default);
                    }
                }
            }
            break;
        }
        case '(': {
        	++level_;
            this->token.value = "(";
            bracket_depth++; make_token(TokenType::ParenOpen,TokenKind::LeftParen,TokenClass::Default);
          break;
        }
        case ')': {
        	--level_;
            this->token.value = ")";
            if(bracket_depth>0) bracket_depth--; make_token(TokenType::ParenClose,TokenKind::RightParen,TokenClass::Default);
          break;
        }
        case '{': {
        	++level_;
            this->token.value = "{";
            bracket_depth++; make_token(TokenType::BraceOpen,TokenKind::LeftBrace,TokenClass::Default);
          break;
        }
        case '}': {
        	--level_;
            this->token.value = "}";
            if(bracket_depth>0) bracket_depth--; make_token(TokenType::BraceClose,TokenKind::RightBrace,TokenClass::Default);
          break;
        }
        case '[': {
        	++level_;
            this->token.value = "[";
            bracket_depth++; make_token(TokenType::BracketOpen,TokenKind::LeftBracket,TokenClass::Default);
          }
        break;
        case ']': {
        	--level_;
            this->token.value = "]";
            if(bracket_depth>0) bracket_depth--; make_token(TokenType::BracketClose,TokenKind::RightBracket,TokenClass::Default);
          break;
        }
        case '?': {
            // `??` / `??=` null-coalescing, `?.` / `?[` optional chaining,
            // else the `?` of the C-style ternary `c ? a : b`. Two spellings
            // stay the ternary's: `c ? .5 : 1` (a digit after `?.`) and
            // `c ? [1] : [2]` - `?[` is optional indexing only when the `?`
            // is glued to its receiver (`a?[k]`); `a?.[k]` always is.
            char n1 = source.peek_char(), n2 = source.peek_char(1);
            char before = source.peek_char(-2);
            bool glued = before != '\0' && !std::isspace((unsigned char)before);
            if (n1 == '?' && n2 == '=') {
                source.read_char(); source.read_char();
                this->token.value = "?\?=";
                make_token(TokenType::NullCoalesceAssign,TokenKind::QuestionMark,TokenClass::Assignment);
            } else if (n1 == '?') {
                source.read_char();
                this->token.value = "??";
                make_token(TokenType::NullCoalesce,TokenKind::QuestionMark,TokenClass::Operator);
            } else if (n1 == '.' && !std::isdigit((unsigned char)n2) && n2 != '.') {
                source.read_char();
                this->token.value = "?.";
                make_token(TokenType::OptDot,TokenKind::QuestionMark,TokenClass::Delimiter);
            } else if (n1 == '[' && glued) {
                // the `[` stays for the parser: OptBracket then BracketOpen
                this->token.value = "?[";
                make_token(TokenType::OptBracket,TokenKind::QuestionMark,TokenClass::Delimiter);
            } else {
                this->token.value = "?";
                make_token(TokenType::QuestionMark,TokenKind::QuestionMark,TokenClass::Delimiter);
            }
          break;
        }
        case ':': {
            if(source.peek_char()=='=') {
                // Walrus operator :=
                source.read_char(); // consume '='
                this->token.value = ":=";
                make_token(TokenType::Assign,TokenKind::Assign,TokenClass::Operator);
            } else if(source.peek_char()!='>') {
                 this->token.value = ":";
                make_token(TokenType::Colon,TokenKind::Colon,TokenClass::Delimiter);
            } else {
                source.read_char();
                this->token.value = ":>";
                make_token(TokenType::ColonIn,TokenKind::ColonIn,TokenClass::Delimiter);
            }
          break;
        }
        case '@': {
              if (this->source.peek_char() == '"') {
                potential_keyword = false;
                source.read_char();
                this->consume_string(source.current_char);
                this->token.type(TokenType::Identifier);
              } else if (this->source.peek_char() == '=') {
                // `a @= b` (round 77: it read as a decorator `@` and `=`)
                this->source.read_char();
                this->token.value = "@=";
                make_token(TokenType::MatMulAssign,TokenKind::At,TokenClass::Assignment);
              } else {
                this->token.value = "@";
                make_token(TokenType::At,TokenKind::At,TokenClass::Delimiter);
              }
            break;
        }
        case '&': {
            switch (this->source.peek_char()) {
                case '&': {
                    this->source.read_char();
                    switch (this->source.peek_char()) {
                         case '=':{
                            this->token.value = "&&=";
                            this->source.read_char();
                            make_token(TokenType::AndAssign,TokenKind::AndEqual,TokenClass::Assignment);
                         }
                         break;
                         default: {
                            this->token.value = "&&";
                            make_token(TokenType::And,TokenKind::And,TokenClass::Operator);
                        }
                        break;
                    }
                    break;
                }
                default: {
                    switch (this->source.peek_char()) {
                         case '=':{
                            this->token.value = "&=";
                            this->source.read_char();
                            make_token(TokenType::BinAndAssign,TokenKind::BinAndEqual,TokenClass::Assignment);
                         }
                         break;
                         default: {
                            this->token.value = "&";
                            make_token(TokenType::BinAnd,TokenKind::BinAnd,TokenClass::Operator);
                        }
                        break;
                    }
                    break;
                }
          }
        break;
        }
        case '|': {
            switch (this->source.peek_char()) {
                case '|': {
                    this->source.read_char();
                    switch (this->source.peek_char()) {
                         case '=': {
                            this->token.value = "||=";
                            this->source.read_char();
                            make_token(TokenType::OrAssign,TokenKind::OrEqual,TokenClass::Assignment);
                         }
                         break;
                         default: {
                            this->token.value = "||";
                            make_token(TokenType::Or,TokenKind::Or,TokenClass::Operator);
                        }
                        break;
                    }
                    break;
                }
                default: {
                    switch (this->source.peek_char()) {
                         case '=':{
                            this->token.value = "|=";
                            this->source.read_char();
                            make_token(TokenType::BinOrAssign,TokenKind::BinOrEqual,TokenClass::Assignment);
                         }
                         break;
                         default: {
                            this->token.value = "|";
                            make_token(TokenType::BinOr,TokenKind::BinOr,TokenClass::Operator);
                        }
                        break;
                    }
                    break;
                }
          }
        break;
        }
        case '^': {
            switch (this->source.peek_char()) {
                case '^': {
                    this->source.read_char();
                    switch (this->source.peek_char()) {
                         case '=':{
                            this->token.value = "^^=";
                            this->source.read_char();
                            make_token(TokenType::XorAssign,TokenKind::XorEqual,TokenClass::Assignment);
                         }
                         break;
                         default: {
                            this->token.value = "^^";
                            make_token(TokenType::Xor,TokenKind::Xor,TokenClass::Operator);
                        }
                        break;
                    }
                    break;
                }
                default: {
                    switch (this->source.peek_char()) {
                         case '=':{
                            this->token.value = "^=";
                            this->source.read_char();
                            make_token(TokenType::BinXorAssign,TokenKind::BinXorEqual,TokenClass::Assignment);
                         }
                         break;
                         case '/':{
                            this->consume_regex(source.current_char);
                         }
                         break;
                         default: {
                            this->token.value = "^";
                            make_token(TokenType::BinXor,TokenKind::BinXor,TokenClass::Operator);
                        }
                        break;
                    }
                    break;
                }
          }
        break;
        }
        case '~': {
            switch (this->source.peek_char()) {
                case '=': {
                    this->token.value = "~=";
                    this->source.read_char();
                    make_token(TokenType::ComplementAssign,TokenKind::TildeEqual,TokenClass::Assignment);
                break;
                }
                default:
                    this->token.value = "~";
                    make_token(TokenType::Complement,TokenKind::Tilde,TokenClass::Operator);
                break;
            }
        break;
        }
        case '!': {
            switch (this->source.peek_char()) {
                case '=': {
                    this->source.read_char();
                    switch (this->source.peek_char()) {
                         case '=': {
                            this->token.value = "!==";
                            this->source.read_char();
                            make_token(TokenType::NotDeepEqual,TokenKind::NotDeepEqual,TokenClass::Relational);
                         break;
                         }
                         default: {
                            this->token.value = "!=";
                            make_token(TokenType::NotEqual,TokenKind::NotEqual,TokenClass::Relational);
                        break;
                        }
                    }
                break;
                }
                default: {
                    this->token.value = "!";
                    make_token(TokenType::Not,TokenKind::Not,TokenClass::Relational);
                break;
                }
            }
            break;
        }
        case '>': {
            switch (this->source.peek_char()) {
                case '=': {
                    this->token.value = ">=";
                    this->source.read_char();
                    make_token(TokenType::GreatEqual,TokenKind::GreaterEqual,TokenClass::Relational);
                break;
                }
                case '>': {
                    this->source.read_char();
                    this->consume_right_shift();
                break;
                }
                default: {
                    this->token.value = ">";
                    make_token(TokenType::Great,TokenKind::Greater,TokenClass::Relational);
                break;
                }
              }
        break;
        }
        case '<': {
            // round 88: `<>` is `!=` in Python-language source compiled with
            // `from __future__ import barry_as_FLUFL` (CPython's flag; its
            // front end has already checked the source)
            if (python_names && this->source.peek_char() == '>' &&
                (nypyfront::current_flags() & nypyfront::CF_BARRY_AS_BDFL)) {
                this->source.read_char();
                this->token.value = "!=";
                make_token(TokenType::NotEqual,TokenKind::NotEqual,TokenClass::Relational);
                break;
            }
            switch (this->source.peek_char()) {
                case '=': {
                    this->token.value = "<=";
                    this->source.read_char();
                    make_token(TokenType::LessEqual,TokenKind::LessEqual,TokenClass::Relational);
                break;
                }
                case '-': {
                    this->token.value = "<-";
                    this->source.read_char();
                    make_token(TokenType::LeftArrow,TokenKind::LeftArrow,TokenClass::Delimiter);
                break;
                }
                case '<':
                    this->source.read_char();
                    this->consume_left_shift();
                break;
                case ':': {
                    this->token.value = "<:";
                    this->source.read_char();
                    make_token(TokenType::InColon,TokenKind::InColon,TokenClass::Delimiter);
                break;
                }
                default: {
                    this->token.value = "<";
                    make_token(TokenType::Less,TokenKind::Less,TokenClass::Relational);
                break;
                }
            }
        break;
        }
        case '%': {
            switch (this->source.peek_char()) {
                case '=': {
                    this->token.value = "%=";
                    this->source.read_char();
                    make_token(TokenType::ModAssign,TokenKind::PercentEqual,TokenClass::Assignment);
                    break;
                }
                default:
                    this->token.value = "%";
                    make_token(TokenType::Mod,TokenKind::Percent,TokenClass::Operator);
                break;
            }
          break;
        }
        case '=': {
            switch (this->source.peek_char()) {
                case '=': {
                  this->source.read_char();
                  if(source.peek_char()=='=') {
                    this->source.read_char();
                    this->token.value = "==";
                    make_token(TokenType::DeepEqual,TokenKind::DeepEqual,TokenClass::Relational);
                  } else make_token(TokenType::Equal,TokenKind::Equal,TokenClass::Relational);
                  break;
                }
                case '>': {
                    this->token.value = "=>";
                    this->source.read_char();
                    // Fat-arrow: JS/C++ arrow function syntax  x => expr  or  (p) => expr
                    make_token(TokenType::RightArrow,TokenKind::RightArrow,TokenClass::Operator);
                  break;
                }
                default: {
                    this->token.value = "=";
                    make_token(TokenType::Assign,TokenKind::Assign,TokenClass::Assignment);
                  break;
                }
            }
            break;
        }
        /// + -  *
        case '+': {
            // round 79: x++y / x--y are Python's x + (+y) / x - (-y): after
            // an operand, a ++ or -- glued to another operand is two
            // operators, not Nython's postfix increment / decrement
            // (_pydecimal's `a--n//a>>1` read as a decrement)
            if (this->source.peek_char() == '+' && glued_unary()) {
                this->token.value = "+";
                make_token(TokenType::Add,TokenKind::Plus,TokenClass::Operator);
                break;
            }
            switch (this->source.peek_char()) {
                case '+': {
                  this->token.value = "++";
                  this->source.read_char();
                  make_token(TokenType::DoubleAdd,TokenKind::DoublePlus,TokenClass::Operator);
                  break;
                }
                case '=': {
                    this->token.value = "+=";
                    this->source.read_char();
                    make_token(TokenType::AddAssign,TokenKind::PlusEqual,TokenClass::Assignment);
                  break;
                }
                default: {
                    this->token.value = "+";
                    make_token(TokenType::Add,TokenKind::Plus,TokenClass::Operator);
                  break;
                }
            }
            break;
        }
        case '-': {
            if (this->source.peek_char() == '-' && glued_unary()) {   // round 79: see '+'
                this->token.value = "-";
                make_token(TokenType::Sub,TokenKind::Minus,TokenClass::Operator);
                break;
            }
            switch (this->source.peek_char()) {
                case '-': {
                  this->token.value = "--";
                  this->source.read_char();
                  make_token(TokenType::DoubleSub,TokenKind::DoubleMinus,TokenClass::Operator);
                  break;
                }
                case '=': {
                    this->token.value = "-=";
                    this->source.read_char();
                    make_token(TokenType::SubAssign,TokenKind::MinusEqual,TokenClass::Assignment);
                  break;
                }
                 case '>': {
                    this->token.value = "->";
                    this->source.read_char();
                    make_token(TokenType::RightArrow,TokenKind::RightArrow,TokenClass::Operator);
                  break;
                }
                default: {
                    this->token.value = "-";
                    make_token(TokenType::Sub,TokenKind::Minus,TokenClass::Operator);
                  break;
                }
            }
            break;
        }
        case '*': {
            switch (this->source.peek_char()) {
                case '*': {
                  this->source.read_char();
                  if(source.peek_char() == '=') {
                    this->source.read_char();
                    this->token.value = "**=";
                    make_token(TokenType::ExpAssign,TokenKind::ExpEqual,TokenClass::Operator);
                  } else {
                    this->token.value = "**";
                    make_token(TokenType::Exp,TokenKind::Exp,TokenClass::Operator);
                  }
                  break;
                }
                case '=': {
                    this->token.value = "*=";
                    this->source.read_char();
                    make_token(TokenType::MulAssign,TokenKind::StarEqual,TokenClass::Assignment);
                  break;
                }
                default: {
                    this->token.value = "*";
                    make_token(TokenType::Mul,TokenKind::Star,TokenClass::Operator);
                  break;
                }
            }
            break;
        }
        case '#': {
            token.value = "#";
            consume_comment();
        break;
        }
        case '/':{
            char c1 = source.read_char();
            switch(c1) {
                case '/': {
                    // Check for //= first (always floor div assign)
                    char c2 = source.peek_char();
                    if (c2 == '=') {
                        source.read_char(); // consume =
                        token.value = "//=";
                        make_token(TokenType::DivAssign, TokenKind::Assign, TokenClass::Operator);
                        break;
                    }
                    // Disambiguate: // as floor div vs // as comment
                    // (round 87: Python-language source has no // comments,
                    // and an operand that starts with a quote, a bracket, a
                    // brace or ~ makes it floor division - `1 // 'a'`, `x //
                    // [2]` read as a comment)
                    bool is_floordiv = python_names;
                    auto operand_start = [](char c) {
                        return c == '\'' || c == '"' || c == '[' || c == '{' || c == '~';
                    };
                    if (c2 == ' ' || c2 == '\t') {
                        char c3 = source.peek_char(1);
                        if ((c3 >= '0' && c3 <= '9') || c3 == '(' || c3 == '-'
                            || (c3 >= 'a' && c3 <= 'z') || (c3 >= 'A' && c3 <= 'Z') || c3 == '_' || operand_start(c3))
                            is_floordiv = true;
                    } else if ((c2 >= '0' && c2 <= '9') || c2 == '(' || c2 == '-'
                               || (c2 >= 'a' && c2 <= 'z') || (c2 >= 'A' && c2 <= 'Z')
                               || c2 == '_' || c2 == '$' || operand_start(c2)) {
                        is_floordiv = true;
                    }
                    if (is_floordiv) {
                        token.value = "//";
                        make_token(TokenType::Div, TokenKind::Slash, TokenClass::Operator);
                    } else {
                        token.value = "//";
                        consume_comment();
                    }
                }
                break;
                case '*':
                    token.value = "/*";
                    consume_multiline_comment();
                break;
                case '=':
                    this->token.value = "/=";
                    make_token(TokenType::DivAssign,TokenKind::SlashEqual,TokenClass::Assignment);
                break;
                default:
                    source.put_char();
                    this->token.value = "/";
                    make_token(TokenType::Div,TokenKind::Slash,TokenClass::Operator);
                break;

            }
        break;
        }
        case '\\':{
            char c = source.peek_char(); /// \x0087
            if(c == 'x') {
                /// decode hex
                std::stack<char> decoded;
                char result = 0;
                do{
                    c = source.read_char();
                    if(c != 'x') break;
                    c = source.read_char();
                    if(!is_hex(c)) {
                        source.put_char();
                        c = 'x';
                        break;
                    }
                    result = hex2num(c) << 4;
                    char c1 = source.read_char();
                    if(!is_hex(c1)) {
                        source.put_char();
                        source.put_char();
                        c = 'x';
                        break;
                    }
                    result |= hex2num(c1);
                    decoded.push(result);
                }while((c = source.read_char()) == '\\');
                while(!decoded.empty()) {
                    source.put_char();
                    decoded.pop();
                }
            } else {
                // `\` immediately before a real line break is a line
                // continuation: consumed, no token, so the next physical
                // line lexes as if it continued this one. Anything else
                // after `\` is the RevDiv ("\", floor division — a second
                // spelling of `//`, see NythonExecutor.hpp/VirtualMachine.hpp)
                // operator, or RevDivAssign for `\=`.
                //
                // This used to unconditionally treat any `\` not directly
                // followed by '\n'/'\x0c' as a "Line Continuation Error" and
                // return before ever reaching the RevDiv/RevDivAssign checks
                // below — which made those checks dead code no source file
                // could actually reach: `\` followed by '=' hit the error
                // path (since '=' is neither '\n' nor '\x0c') just like `\`
                // followed by anything else, so `10 \ 2` and `x \= 3` both
                // failed to lex at all instead of being read as operators.
                if(c == '\r') {
                    source.read_char();
                    if(source.peek_char() == '\n') source.read_char();
                    return;
                }
                if(c == '\n' || c == '\x0c') {
                    source.read_char();
                    return;
                }
                if(c=='=') {
                    source.read_char();
                    this->token.value = "\\=";
                    make_token(TokenType::RevDivAssign,TokenKind::AntiSlashEqual,TokenClass::Assignment);
                } else if(c=='\0' && source.isAtEnd()) {
                    // Bare trailing backslash with nothing after it at all.
                    errors++;
                    Token token = {
                        {TokenType::LineContinuationError, TokenKind::Error, TokenClass::Default},
                        {"Line Continuation Error"},
                        source.location
                    };
                    logger << Log(
                        LogType::error,
                        "Line Continuation Error",
                        source.location.row,
                        source.location.column
                    );
                    tokens.push_back(token);
                    add_info_item(LexerInfoLevel::Error,token);
                    return;
                } else {
                    this->token.value = "\\";
                    make_token(TokenType::RevDiv,TokenKind::AntiSlash,TokenClass::Operator);
                }
            }
        }
        break;
        default: {
          if (is_ident_char(source.current_char, true)) {
            this->consume_ident();
            potential_keyword = true;
          } else if(source.current_char!=-1 && source.current_char!='\0') {
            // ── Dynamic symbolic operator scan ──────────────────────
            // Try to greedily match a registered dynamic operator symbol.
            // We peek ahead to build candidate strings and match longest-first.
            auto& dynreg = nython::DynamicLangRegistry::instance();
            if (!dynreg.operators().empty()) {
                // Find the longest registered symbol that starts here.
                // operators() is sorted longest-first.
                std::string matched_sym;
                for (auto& dop : dynreg.operators()) {
                    const std::string& sym = dop.symbol;
                    if (sym.empty()) continue;
                    if (sym[0] != source.current_char) continue;
                    // Check remaining chars via peek
                    bool ok = true;
                    for (size_t si = 1; si < sym.size(); si++) {
                        if (source.peek_char((int)si - 1) != sym[si]) { ok = false; break; }
                    }
                    if (ok) { matched_sym = sym; break; }
                }
                if (!matched_sym.empty()) {
                    // Consume the remaining chars (first already consumed by read_char)
                    for (size_t si = 1; si < matched_sym.size(); si++)
                        source.read_char();
                    this->token.value = "__dynop:" + matched_sym;
                    make_token(TokenType::Identifier, TokenKind::Identifier, TokenClass::Identifier);
                    potential_keyword = false;
                    break;
                }
            }
            this->unexpectedChar();
          }
        break;
        }
    }
    // Change the type of keyword tokens
    if (this->token.type() == TokenType::Identifier && potential_keyword) {
        bool matched_kw = false;
        for(const auto& kw : Keywords()) {   // round 82: by reference (a string copied per keyword per identifier: 8% of the startup)
            if(this->token.value == kw.value) {
                this->token.ident = kw.ident;
                matched_kw = true;
                break;
            }
        }
        // round 86: in Python-language source Nython's literal spellings and
        // `elseif` are ordinary names (`true = 3`, `def f(elseif=1)`), as they
        // are to CPython; True / False / None stay the literals. (Tested after
        // the loop: inside it the loop ran 0.9M more instructions at startup.)
        if (matched_kw && __builtin_expect(python_names, 0) && is_nython_literal_word(this->token.value))
            this->token.ident = TokenIdent(TokenType::Identifier, TokenKind::Identifier, TokenClass::Identifier);
        // round 87: and `super` is a name there (`super = 1`, a parameter, a
        // module's own `super`) - only `super(` stays the builtin's call,
        // which the engines run with the method's class and receiver
        if (matched_kw && __builtin_expect(python_names, 0) && this->token.type() == TokenType::Super) {
            int c = source.current_char, k = 0;
            while (c == ' ' || c == '\t') c = source.peek_char(k++);
            if (c != '(')
                this->token.ident = TokenIdent(TokenType::Identifier, TokenKind::Identifier, TokenClass::Identifier);
        }
        // Check dynamic tokens from DynamicLangRegistry
        if (!matched_kw) {
            auto& reg = nython::DynamicLangRegistry::instance();
            for (auto& dtok : reg.tokens()) {
                if (dtok.name.empty()) continue;
                bool match = false;
                if (dtok.pattern.empty()) {
                    // Exact keyword match
                    match = (this->token.value == dtok.name);
                } else {
                    // Regex match
                    try {
                        std::regex re("^(?:" + dtok.pattern + ")$");
                        match = std::regex_match(this->token.value, re);
                    } catch (...) {
                        match = (this->token.value == dtok.name);
                    }
                }
                if (match) {
                    // Tag as DynamicKeyword — use identifier type but mark value
                    // We encode the dynamic token ID in the token value prefix "__dyntok:ID:VALUE"
                    this->token.value = "__dyntok:" + std::to_string(dtok.token_id) + ":" + this->token.value;
                    // Keep as Identifier type; executor/parser will decode
                    break;
                }
            }
        }
    }
    if(source.isAtEnd() && token.type() == TokenType::Invalid) {
    	token.value = "newline";
    	make_token(TokenType::NewLine, TokenKind::NewLine, TokenClass::Delimiter);
    }
    // Ignore tokens which are not relevant for parsing
    if (this->token.type() != TokenType::Comment && this->token.type() != TokenType::Whitespace) {
         this->tokens.push_back(this->token);
    }
}

void Lexer::consume_numeric() {
    // Check the number prefix
    if (source.current_char == '0') {
        char cp = source.peek_char();
        switch(cp) {
			case 'b': case 'B':{
                source.read_char();
			    source.read_char();
                this->consume_binary();
                break;
            }
			case 'x': case 'X': {
			    source.read_char();
			    source.read_char();
                this->consume_hex();
                break;
            }
			case 'o': case 'O':{
                source.read_char();
			    source.read_char();
                this->consume_octal();
                break;
            }
			case 'j': case 'J':{
                // 0j: the decimal path reads imaginary literals (consume_cplx
                // lost the character after them: print(0j) was a syntax error)
                this->consume_decimal();
                break;
            }
			case '.': case 'e': case 'E':{
                this->consume_decimal();
                break;
            }
			default: {
                this->consume_decimal();
            }
            break;
		}
    }else this->consume_decimal();
}

inline bool isExponential(char cp) {
    return cp == 'e' || cp == 'E';
}

inline bool isUnits(char first) {
    switch(first) {
		case 'T':
		case 'G':
		case 'K':
		case 'k':
		case 'M':
		case 'm':
		case 'u':
		case 'n':
		case 'p':
		case 'f':
		case 'a':
        return true;
		default:
        return false;
	}
	return false;
}

inline void units(char first,std::stringstream& decoder) {
	switch(first) {
		case 'T':
			decoder << "e+12";
		break;
		case 'G':
			decoder << "e+9";
		break;
		case 'M':
			decoder << "e+6";
		break;
		case 'K':
		case 'k':
			decoder << "e+3";
		break;
		case 'm':
			decoder << "e-3";
		break;
		case 'u':
			decoder << "e-6";
		break;
		case 'n':
			decoder << "e-9";
		break;
		case 'p':
			decoder << "e-12";
		break;
		case 'f':
			decoder << "e-15";
		break;
		case 'a':
			decoder << "e-18";
		break;
		default:
		break;
	}
}

inline bool isComplex(char cp) {
    return cp == 'j' or cp == 'J';
}

// The decimal digits of a suffixed number literal as the lexer spelled it
// ("2.5e+3", "1500e-3", "1e3e+3": mantissa, then the exponents written and
// implied by the suffix) when its value is a whole number; "" otherwise.
static std::string scaled_suffix_integer(const std::string& lit) {
    std::string mant;
    long exp10 = 0;
    size_t i = 0;
    while (i < lit.size() && lit[i] != 'e' && lit[i] != 'E') mant += lit[i++];
    while (i < lit.size()) {
        i++;                                   // the 'e'
        size_t start = i;
        if (i < lit.size() && (lit[i] == '+' || lit[i] == '-')) i++;
        while (i < lit.size() && std::isdigit((unsigned char)lit[i])) i++;
        if (i == start) return std::string();
        try { exp10 += std::stol(lit.substr(start, i - start)); } catch (...) { return std::string(); }
    }
    std::string digits;
    long frac = 0;
    bool point = false;
    for (char c : mant) {
        if (c == '.') { point = true; continue; }
        if (!std::isdigit((unsigned char)c)) return std::string();
        digits += c;
        if (point) frac++;
    }
    if (digits.empty()) return std::string();
    long shift = exp10 - frac;                 // value = digits * 10^shift
    if (shift < 0) {
        // Whole only if the digits dropped are all zeros.
        long drop = -shift;
        if (drop > (long)digits.size()) {
            for (char c : digits) if (c != '0') return std::string();
            return "0";
        }
        for (size_t k = digits.size() - (size_t)drop; k < digits.size(); k++)
            if (digits[k] != '0') return std::string();
        digits.resize(digits.size() - (size_t)drop);
    } else {
        if (shift > 4000) return std::string();
        digits.append((size_t)shift, '0');
    }
    size_t nz = digits.find_first_not_of('0');
    return nz == std::string::npos ? std::string("0") : digits.substr(nz);
}

void Lexer::consume_decimal() {
    char cp;
    char numchar;
    bool point_passed  = false;
    bool complx_passed = false;
    bool units_passed  = false;
    bool expone_passed = false;
    bool digits_passed = false;
    std::stringstream decoder;
    decoder << std::dec;
    decoder << static_cast<char>(source.current_char);
    if( source.current_char == '.' ) point_passed = true;
    if( is_digit(source.current_char) ) digits_passed = true;
    while (true) {
        cp = source.read_char();
        // Skip underscores
        if (cp == '_') continue;
        // Parse float point
        if (cp == '.') {
          if (point_passed) {
            break;
          }
          if (Lexer::is_numeric(source.peek_char())) {
            point_passed = true;
            decoder << '.';
          } else {
            if( isExponential(source.peek_char()) ) {
                if(expone_passed) break;
                expone_passed = true;
            }else if( isUnits(source.peek_char()) ) {
                if(units_passed) break;
                units_passed = true;
            }else if( isComplex(source.peek_char()) ) {
                if(complx_passed) break;
                complx_passed = true;
            }else {
                break;
            }
          }
          continue;
        }
        if (isExponential(cp)) {
            numchar = static_cast<char>(cp);
            decoder << numchar;
            cp = source.read_char();
            if(expone_passed) break;
            if(!digits_passed) break;
            expone_passed = true;
            numchar = static_cast<char>(cp);
            decoder << numchar;
        }else if (isUnits(char(cp))) {
            if(units_passed) break;
            if(!digits_passed) break;
            units_passed = true;
            numchar = static_cast<char>(cp);
            units(numchar, decoder);
        }else if (isComplex(cp)) {
            if(complx_passed) break;  /// should remove
            if(!digits_passed) break;   /// should remove
            complx_passed = true;
            numchar = static_cast<char>(cp);
            decoder << numchar;
            break;
        }else if (Lexer::is_numeric(cp)) {
            if(!expone_passed)  digits_passed = true;
            if(!units_passed)   digits_passed = true;
            if(!complx_passed)  digits_passed = true;
            numchar = static_cast<char>(cp);
            decoder << numchar;
        }else break;
    }
    source.put_char();
    if (cp == '.' && !point_passed) {
        // the '.' was put back: peek_char() is it, peek_char(1) what follows
        cp = source.peek_char(1);
        // `5.` is a float before a space and before what ends an operand
        // (`[5., 0.]`, `f(1.)`; round 77) - `1.+(2, 3)` stays a member call
        if(std::isspace(cp) || cp == ',' || cp == ')' || cp == ']' || cp == '}' || cp == ':' || cp == ';'
           || cp == '#' || cp == '\0') {
        	source.read_char();
        	decoder << '.';
        	point_passed = true;
        }
    }
    this->token.value = decoder.str();
    // A unit suffix (1k, 2.5M, 3m, 10u ...) scales the number by a power of
    // ten. The literal is an exact integer when the scaled value is whole
    // (1k == 1000, 2.5k == 2500, 2000m == 2) and a float only when it is
    // fractional (1m == 0.001, 1500m == 1.5); arithmetic then follows the
    // operation (1k / 3 is a float, 1k // 3 and 1k * 2 are ints). It used
    // to be a float always. Worked out on the digits, not in binary
    // floating point, so 1.1k is exactly 1100.
    if ( units_passed && !complx_passed ) {
        std::string whole = scaled_suffix_integer(this->token.value);
        if (!whole.empty()) {
            this->token.value = whole;
            make_token(TokenType::Integer,TokenKind::Number,TokenClass::Literal);
            return;
        }
    }
    //Check if we parsed a complex
    if ( complx_passed ) {
        source.read_char();
        make_token(TokenType::Complex,TokenKind::Number,TokenClass::Literal);
    }
    // Check if we parsed a float
    else if (point_passed || units_passed || expone_passed) {
        make_token(TokenType::Float,TokenKind::Number,TokenClass::Literal);
    } else {
        make_token(TokenType::Integer,TokenKind::Number,TokenClass::Literal);
    }
}

void Lexer::consume_hex() {
    bool point_passed = false;
    this->token.value.clear();
    this->token.value.append("0x");
    // `0x_ff`, `0xff_ff`: an underscore between digits (round 77)
    if (source.current_char == '_' && Lexer::is_hex(source.peek_char())) source.read_char();
    // There has to be at least one hex character
    if (!Lexer::is_hex(source.current_char)) {
        this->unexpectedChar();
    }
    char cp = source.current_char;
    while (true) {
        if (Lexer::is_hex(cp)) {
            this->token.value += static_cast<char>(cp);
            cp = source.read_char();
        } else if (cp == '_' && Lexer::is_hex(source.peek_char())) {
            cp = source.read_char();
        } else if (cp == '.') {
            if (point_passed) {
                break;
            }
            point_passed = true;
            this->token.value += static_cast<char>(cp);
            cp = source.read_char();
        }else {
            break;
        }
    }
    source.put_char(); // put back the non-octal character
    if(this->token.value.size() <= 2) {
		make_token(TokenType::Invalid, TokenKind::Error,TokenClass::Invalid);
		this->unexpectedChar();
	}
    if(point_passed) make_token(TokenType::Float,TokenKind::Number,TokenClass::Literal);
    else make_token(TokenType::Integer,TokenKind::Number,TokenClass::Literal);
}

void Lexer::consume_octal() {
    bool point_passed = false;
    this->token.value.clear();
    this->token.value.append("0o");
    if (source.current_char == '_' && Lexer::is_octal(source.peek_char())) source.read_char();   // 0o_17 (round 77)
    // There has to be at least one hex character
    if (!Lexer::is_octal(source.current_char)) {
        this->unexpectedChar();
    }
    char cp = source.current_char;
    while (true) {
        if (Lexer::is_octal(cp)) {
            this->token.value += static_cast<char>(cp);
            cp = source.read_char();
        } else if (cp == '_' && Lexer::is_octal(source.peek_char())) {
            cp = source.read_char();
        }else if (cp == '.') {
            if (point_passed) {
                break;
            }
            point_passed = true;
            this->token.value += static_cast<char>(cp);
            cp = source.read_char();
        } else {
            break;
        }
    }
    source.put_char(); // put back the non-octal character
    if(this->token.value.size() <= 2) {
		make_token(TokenType::Invalid, TokenKind::Error,TokenClass::Invalid);
		this->unexpectedChar();
	}
    if(point_passed) make_token(TokenType::Float,TokenKind::Number,TokenClass::Literal);
    else make_token(TokenType::Integer,TokenKind::Number,TokenClass::Literal);
}

void Lexer::consume_binary() {
    bool point_passed = false;
    this->token.value.clear();
    this->token.value.append("0b");
    if (source.current_char == '_' && Lexer::is_binary(source.peek_char())) source.read_char();   // 0b_1010 (round 77)
    // There has to be at least one hex character
    if (!Lexer::is_binary(source.current_char)) {
        this->unexpectedChar();
    }
    char cp = source.current_char;
    while (true) {
        if (Lexer::is_binary(cp)) {
            this->token.value += static_cast<char>(cp);
            cp = source.read_char();
        } else if (cp == '_' && Lexer::is_binary(source.peek_char())) {
            cp = source.read_char();
        }else if (cp == '.') {
            if (point_passed) {
                break;
            }
            point_passed = true;
            this->token.value += static_cast<char>(cp);
            cp = source.read_char();
        } else {
            break;
        }
    }
    source.put_char(); // put back non-binary char
    if(this->token.value.size() <= 2) {
		make_token(TokenType::Invalid, TokenKind::Error,TokenClass::Invalid);
		this->unexpectedChar();
	}
    if(point_passed) make_token(TokenType::Float,TokenKind::Number,TokenClass::Literal);
    else make_token(TokenType::Integer,TokenKind::Number,TokenClass::Literal);
}

void Lexer::consume_cplx() {
    char numchar = static_cast<char>(source.current_char);
    std::stringstream decoder;
    decoder << numchar;
    source.read_char();
    numchar = static_cast<char>(source.current_char);
    source.read_char();
    this->token.value = decoder.str();
    make_token(TokenType::Complex,TokenKind::Number,TokenClass::Literal);
}

void Lexer::consume_whitespace(bool should_indent) {
	char cp = source.current_char;
	int col = cp == ' '? 1: cp == '\t'? int(TabSize): 0;
	while (true) {
        cp = this->source.read_char();
        col += cp == ' '? 1: cp == '\t'? int(TabSize): 0;
        if (cp != ' ' && cp != '\t') break;
    }
    source.put_char();
    if(!should_indent) {
    	this->token.value = " ";
    	make_token(TokenType::Whitespace, TokenKind::Whitespace, TokenClass::Default);
    } else {
    	indent = col;
		indent_stack.push_back(indent);
		this->token.value = std::to_string(col);
		make_token(TokenType::Indent, TokenKind::Indent, TokenClass::Delimiter);
    }
}

bool Lexer::handle_indentation() {
    const int tab_size = int(TabSize);
    int col = 0;
    // Indentation is meaningless inside a bracketed expression. A list whose
    // header wraps —
    //     for j in ["x", "y",
    //               "z"]:
    //         var t = 1
    // — used to push an Indent for the continuation line's 10 spaces and then a
    // Dedent for the body's 4, which cancelled out, so the body never got an
    // Indent token and its first statement failed to parse. Skip the whitespace
    // and leave the indent stack untouched while any bracket is open.
    if(bracket_depth > 0) {
        char cc = -1;
        for(;;) {
            cc = source.read_char();
            if(cc != ' ' && cc != '\t') break;
        }
        source.put_char();
        return false;
    }
    char c = -1;
    for(;;) {
		c = source.read_char();
		if(c == ' '){
			++col;
		}
		else if(c == '\t'){
			col += tab_size;
		}
		else break;
	}
	source.put_char();
	// round 79: a comment-only line does not change the indentation, as in
	// Python's tokenizer - a comment indented deeper than the code around it
	// (a continued trailing comment) or less (one at column 0 inside a
	// function) was an Indent/Dedent and a syntax error
	if(c == '#') return false;
	if(col > indent) {
		///Adjust the current indentation level.
		indent = col;
		indent_stack.push_back(indent);
		this->token.value = std::to_string(col);
		make_token(TokenType::Indent, TokenKind::Indent, TokenClass::Delimiter);
		tokens.push_back(token);
	} else if(col < indent) {
	    /// If the indent is smaller than the last indent, then add as much dedent tokens until the indent matches one on the stack
		while (col < indent && !indent_stack.empty()) {
			this->token.value = std::to_string(indent);
			make_token(TokenType::Dedent, TokenKind::Dedent, TokenClass::Delimiter);
			tokens.push_back(token);
			indent_stack.pop_back();
            indent = indent_stack.size() ? indent_stack[indent_stack.size()-1] : 0;
		}
	}else if (!indent_stack.empty() && indent != indent_stack.back()) {
        // If the indent doesn't match the current indentation level, then report an error
        //make_token( TokenType::MixedIndentError,TokenKind::Error, TokenClass::Invalid);
        //add_info_item(LexerInfoLevel::Error,token);
        /*logger << Log(
            LogType::error,
            "MixedIndentError: The indentation does not match any outer indentation level.",
            source.location.row,
            source.location.column
        );*/
        return false;
    }
	return true;
}


void Lexer::consume_newline() {
    char cp = source.current_char;
    while ( cp == '\r' || cp == '\n'  ) cp = source.read_char();
    source.put_char();
    this->token.value = "newline";
    make_token(TokenType::NewLine, TokenKind::NewLine, TokenClass::Delimiter);
    tokens.push_back(token);
    handle_indentation();
}

void Lexer::consume_ident() {
    source.appendToFrame(source.current_char);
    while (is_ident_char(source.read_char())) {
        source.appendToFrame(source.current_char);
    }
    source.put_char();
    std::string ident = source.get_current_frame();
    // r"..." / r'...': a raw string - backslashes are kept as written.
    if ((ident == "r" || ident == "R") && (source.peek_char() == '"' || source.peek_char() == '\'')) {
        char q = source.read_char();
        consume_raw_string(q);
        return;
    }
    // b"..." / rb"..." (any case, either order): a bytes literal (round 77).
    if (source.peek_char() == '"' || source.peek_char() == '\'') {
        std::string lo;
        for (char c : ident) lo += (char)((c >= 'A' && c <= 'Z') ? c + 32 : c);
        if (lo == "b" || lo == "rb" || lo == "br") {
            char q = source.read_char();
            consume_bytes(q, lo != "b");
            return;
        }
        // u"..." is a plain string; F"..." an f-string (the parser reads
        // `f` + a string); rf"..." / fR"..." an f-string over a raw string:
        // the `f` token, then the raw text (round 77)
        if (lo == "u") {
            char q = source.read_char();
            consume_string(q);
            return;
        }
        if (lo == "f") { ident = "f"; fstring_next_ = true; }   // round 84: PEP 701
        if (lo == "rf" || lo == "fr") {
            this->token.value = "f";
            make_token(TokenType::Identifier,TokenKind::Identifier,TokenClass::Identifier);
            tokens.push_back(this->token);
            char q = source.read_char();
            consume_raw_string(q);
            return;
        }
    }
    // round 84: PEP 3131 - an identifier with non-ASCII characters is
    // XID_Start XID_Continue* and is NFKC-normalized (`ﬁ = 1` binds `fi`,
    // `ℌ` is `H`), as CPython's tokenizer and parser do. In a Python-mode
    // file (.py, `# nython: python` / `module`) any other character is
    // CPython's SyntaxError ("invalid character '€' (U+20AC)"); Nython
    // source keeps its other identifiers (emoji ...) as they are written.
    bool ascii_ident = true;
    for (char ch : ident) if ((unsigned char)ch >= 0x80) { ascii_ident = false; break; }
    if (!ascii_ident) {
        bool valid = true;
        uint32_t bad = 0;
        size_t k = 0;
        bool first = true;
        while (k < ident.size()) {
            unsigned char b0 = (unsigned char)ident[k];
            size_t len = b0 < 0x80 ? 1 : (b0 & 0xE0) == 0xC0 ? 2 : (b0 & 0xF0) == 0xE0 ? 3 : 4;
            if (k + len > ident.size()) len = 1;
            uint32_t cp = len == 1 ? b0 : len == 2 ? (b0 & 0x1Fu) : len == 3 ? (b0 & 0x0Fu) : (b0 & 0x07u);
            for (size_t j = 1; j < len; j++) cp = (cp << 6) | ((unsigned char)ident[k + j] & 0x3Fu);
            k += len;
            bool ok = cp == '_' || cp == '$' || (first ? nyucd::is_xid_start(cp) : nyucd::is_xid_continue(cp));
            if (!ok) { valid = false; bad = cp; break; }
            first = false;
        }
        if (valid) ident = nyucd::normalize_utf8(nyucd::NFKC, ident);
        else if (python_strings) {
            char hex[16];
            std::snprintf(hex, sizeof hex, "%04X", (unsigned)bad);
            std::string ch;
            if (bad < 0x80) ch += (char)bad;
            else if (bad < 0x800) { ch += (char)(0xC0 | (bad >> 6)); ch += (char)(0x80 | (bad & 0x3F)); }
            else if (bad < 0x10000) { ch += (char)(0xE0 | (bad >> 12)); ch += (char)(0x80 | ((bad >> 6) & 0x3F)); ch += (char)(0x80 | (bad & 0x3F)); }
            else { ch += (char)(0xF0 | (bad >> 18)); ch += (char)(0x80 | ((bad >> 12) & 0x3F)); ch += (char)(0x80 | ((bad >> 6) & 0x3F)); ch += (char)(0x80 | (bad & 0x3F)); }
            this->token.value = nyucd::is_printable(bad) ? "invalid character '" + ch + "' (U+" + hex + ")"
                                                         : std::string("invalid non-printable character U+") + hex;
            errors++;
            make_token(TokenType::UnterminatedStringError,TokenKind::Error, TokenClass::Invalid);
            add_info_item(LexerInfoLevel::Error,token);
            return;
        }
    }
    this->token.value = ident;
    make_token(TokenType::Identifier,TokenKind::Identifier,TokenClass::Identifier);
}

// The body of a raw string literal, its opening quote just read (a single
// quote, or the first of three). Nothing is an escape; a backslash only keeps
// the quote after it from ending the string, as in Python.
void Lexer::consume_raw_string(char q) {
    std::string out;
    int n = 1;
    if (source.peek_char() == q) {
        source.read_char();
        if (source.peek_char() == q) { source.read_char(); n = 3; }
        else { this->token.value = ""; make_token(TokenType::String,TokenKind::String,TokenClass::Default); return; }   // round 80: raw, no ${
    }
    while (true) {
        char c = source.read_char();
        if (c == '\0' || c == (char)-1) {
            this->token.value = out;
            errors++;
            make_token(TokenType::UnterminatedStringError,TokenKind::Error, TokenClass::Invalid);
            add_info_item(LexerInfoLevel::Error,token);
            return;
        }
        if (c == '\\') {
            out += c;
            char d = source.read_char();
            if (d == '\0' || d == (char)-1) continue;
            out += d;
            continue;
        }
        if (c == q) {
            if (n == 1) break;
            if (source.peek_char() == q) {
                source.read_char();
                if (source.peek_char() == q) { source.read_char(); break; }
                out += q; out += q; continue;
            }
        }
        if (c == '\n' && n == 1) {
            this->token.value = out;
            errors++;
            make_token(TokenType::UnterminatedStringError,TokenKind::Error, TokenClass::Invalid);
            add_info_item(LexerInfoLevel::Error,token);
            return;
        }
        out += c;
    }
    this->token.value = out;
    make_token(TokenType::String,TokenKind::String,TokenClass::Default);   // round 80: a raw string never interpolates ${...}
}

// The body of a bytes literal, its opening quote just read. Python's rules:
// only ASCII characters may be written in it, \xhh and \ooo give any byte,
// \u is not an escape, an unknown escape keeps its backslash; a raw one
// (rb"...") keeps every backslash.
void Lexer::consume_bytes(char q, bool raw) {
    std::string out;
    int n = 1;
    if (source.peek_char() == q) {
        source.read_char();
        if (source.peek_char() == q) { source.read_char(); n = 3; }
        else { this->token.value = ""; make_token(TokenType::Bytes,TokenKind::String,TokenClass::Literal); return; }
    }
    auto fail = [&](const char* why) {
        this->token.value = why;
        errors++;
        make_token(TokenType::UnterminatedStringError,TokenKind::Error, TokenClass::Invalid);
        add_info_item(LexerInfoLevel::Error,token);
    };
    while (true) {
        char c = source.read_char();
        if (c == '\0' || c == (char)-1) { fail("unterminated bytes literal"); return; }
        if ((unsigned char)c >= 0x80) { fail("bytes can only contain ASCII literal characters"); return; }
        if (c == '\n' && n == 1) { fail("unterminated bytes literal"); return; }
        if (c == q) {
            if (n == 1) break;
            if (source.peek_char() == q) {
                source.read_char();
                if (source.peek_char() == q) { source.read_char(); break; }
                out += q; out += q; continue;
            }
            out += q; continue;
        }
        if (c != '\\') { if (c != '\r') out += c; continue; }
        char d = source.read_char();
        if (d == '\0' || d == (char)-1) { fail("unterminated bytes literal"); return; }
        if (raw) { out += '\\'; out += d; continue; }
        switch (d) {
            case '\n': break;                       // line continuation
            case '\\': out += '\\'; break;
            case '\'': out += '\''; break;
            case '"': out += '"'; break;
            case 'a': out += '\a'; break;
            case 'b': out += '\b'; break;
            case 'f': out += '\f'; break;
            case 'n': out += '\n'; break;
            case 'r': out += '\r'; break;
            case 't': out += '\t'; break;
            case 'v': out += '\v'; break;
            case 'x': {
                char h1 = source.read_char();
                char h2 = source.read_char();
                if (!is_hex(h1) || !is_hex(h2)) { fail("invalid \\x escape in bytes literal"); return; }
                out += (char)((hex2num(h1) << 4) | hex2num(h2));
                break;
            }
            default:
                if (d >= '0' && d <= '7') {
                    int v = d - '0';
                    for (int k = 0; k < 2 && source.peek_char() >= '0' && source.peek_char() <= '7'; k++)
                        v = v * 8 + (source.read_char() - '0');
                    out += (char)(v & 0xFF);
                } else {
                    out += '\\'; out += d;            // unknown: kept as written
                }
        }
    }
    this->token.value = out;
    make_token(TokenType::Bytes,TokenKind::String,TokenClass::Literal);
}

void Lexer::consume_regex(char first) {
    std::stringstream strbuff;
    char cur;
    bool escaped = false;
    first = source.read_char();
	do {
        cur = source.read_char();
        if(!escaped && cur==first) break;
		if(cur=='\\' && source.peek_char()==first) escaped = true;
		else escaped = false;
		if(!escaped) strbuff << char(cur);
	} while(!source.eof());
	this->token.value = strbuff.str();
	if(cur!=first) {
        errors++;
        make_token( TokenType::UnterminatedRegexError,TokenKind::Error, TokenClass::Invalid);
        add_info_item(LexerInfoLevel::Error,token);
        logger << Log(
            LogType::error,
            "Unterminated Regular Expression Error",
            source.location.row,
            source.location.column - 1
        );
	} else {
        make_token(TokenType::Regex,TokenKind::Regex,TokenClass::Literal);
	}
}

// round 84: PEP 701 - a replacement field of an f-string, its `{` just read:
// copied as written up to its closing `}` (the parser parses it), with the
// strings inside it read whole whatever their quotes, brackets counted, a
// format spec's own fields followed, comments dropped.
void Lexer::read_fstring_field(std::stringstream& out, char first) {
    out << '{';
    int depth = 0;
    bool spec = false;
    std::string prev;   // the identifier characters just before a quote: a string prefix
    while (true) {
        char c = source.read_char();
        if (c == '\0' || c == (char)-1) { source.put_char(); return; }   // unterminated: the caller reports it
        if (spec) {
            if (c == '{') { read_fstring_field(out, first); continue; }
            if (c == '}') { out << '}'; return; }
            if (c == first) { source.put_char(); return; }
            out << c;
            continue;
        }
        if (c == '\'' || c == '"') {
            std::string lo;
            for (char p : prev) lo += (char)((p >= 'A' && p <= 'Z') ? p + 32 : p);
            bool nested_f = !lo.empty() && lo.size() <= 2 && lo.find('f') != std::string::npos
                            && lo.find_first_not_of("rf") == std::string::npos;   // f, rf, fr
            out << c;
            read_nested_string(out, c, nested_f);
            prev.clear();
            continue;
        }
        if (is_ident_part(c)) prev += c; else prev.clear();
        if (c == '#') {   // a comment, to the end of its line
            while (source.peek_char() != '\n' && source.peek_char() != '\0' && source.peek_char() != (char)-1) source.read_char();
            continue;
        }
        if (c == '(' || c == '[' || c == '{') depth++;
        else if (c == ')' || c == ']') { if (depth > 0) depth--; }
        else if (c == '}') {
            if (depth == 0) { out << '}'; return; }
            depth--;
        } else if (c == ':' && depth == 0) spec = true;
        out << c;
    }
}

// The rest of a string literal inside a replacement field, its opening quote
// already copied: copied as written, escapes and all (a nested f-string's
// fields followed in turn).
void Lexer::read_nested_string(std::stringstream& out, char q, bool fstr) {
    int n = 1;
    if (source.peek_char() == q) {
        source.read_char();
        out << q;
        if (source.peek_char() != q) return;   // ''
        source.read_char();
        out << q;
        n = 3;
    }
    int ends = 0;
    while (true) {
        char c = source.read_char();
        if (c == '\0' || c == (char)-1) { source.put_char(); return; }
        if (c == '\\') {
            out << c;
            char d = source.read_char();
            if (d == '\0' || d == (char)-1) { source.put_char(); return; }
            out << d;
            ends = 0;
            continue;
        }
        if (fstr && c == '{') {
            if (source.peek_char() == '{') { source.read_char(); out << "{{"; ends = 0; continue; }
            read_fstring_field(out, q);
            ends = 0;
            continue;
        }
        if (c == '\n' && n == 1) { source.put_char(); return; }   // unterminated: the parser reports it
        out << c;
        if (c == q) {
            if (++ends == n) return;
        } else ends = 0;
    }
}

void Lexer::consume_string(char first) {
    std::stringstream strbuff;
    char cur = first;
    // round 84: PEP 701 - an f-string's fields are read whole
    const bool fstr = fstring_next_;
    fstring_next_ = false;
	int quote_count     = 0;
	int end_quote_count = 0;
	while(cur == first && quote_count < 3) {
		++quote_count;
		cur = source.read_char();
	}
	source.put_char();
	if(quote_count != 2 && quote_count != 6) {
		while(end_quote_count != quote_count) {
			cur = source.read_char();
			if(cur == '\0') {
                this->token.value = source.get_current_frame();
                errors++;
				make_token( TokenType::UnterminatedStringError,TokenKind::Error, TokenClass::Invalid);
				add_info_item(LexerInfoLevel::Error,token);
				logger << Log(
                    LogType::error,
                    "Unterminated String Error",
                    source.location.row,
                    source.location.column
                );
                return;
			}
			// A quote that did not end a triple-quoted string is part of it
			// ("""say "hi" """ kept no quotes, so exec'd source and docstrings
			// lost them) - round 77.
			if(quote_count == 3 && cur != first && end_quote_count > 0)
				for(int q = 0; q < end_quote_count; q++) strbuff << first;
			// round 84: PEP 701 - a replacement field, copied whole ({{ is a brace)
			if(fstr && cur == '{') {
				end_quote_count = 0;
				if(source.peek_char() == '{') { source.read_char(); strbuff << "{{"; continue; }
				read_fstring_field(strbuff, first);
				continue;
			}
			if(cur != '\\' && cur != '\x0c' && cur != '\r') {
				// For triple-quoted strings (quote_count==3), preserve literal newlines
				if(cur == '\n') {
					if(quote_count == 3) strbuff << '\n';
					// single-quoted: newline already handled (error) above
				} else {
					if(cur!=first) strbuff << char(cur);
				}
			}
			if(cur == first) {
				++end_quote_count;
			}else{
				end_quote_count = 0;
				if(cur == '\n' || cur == '\x0c' || cur == '\r') {
					if(quote_count == 1) {
						source.put_char();
						this->token.value = source.get_current_frame();
						errors++;
						make_token( TokenType::UnterminatedStringError,TokenKind::Error, TokenClass::Invalid);
						add_info_item(LexerInfoLevel::Error,token);
						logger << Log(
                            LogType::error,
                            "Unterminated String Error",
                            source.location.row,
                            source.location.column
                        );
						return;
					}
					if(cur == '\r') continue;
				}
				if(cur == '\\') {
					char c = source.read_char();
					switch(c) {
						case '\\':
							strbuff << '\\';
						break;
						case 'a': {
                            strbuff << '\a';
                            break;
                        }
                        case 'b': {
                            strbuff << '\b';
                            break;
                        }
                        case 'n': {
                            strbuff << '\n';
                            break;
                        }
                        case 'r': {
                            strbuff << '\r';
                            break;
                        }
                        case 't': {
                            strbuff << '\t';
                            break;
                        }
                        case 'v': {
                            strbuff << '\v';
                            break;
                        }
                        case 'f': {
                            strbuff << '\f';
                            break;
                        }
                        case 'e': {
                            strbuff << char(0x1B);
                            break;
                        }
						case '"':
							strbuff << '"';
						break;
						case '\'':
							strbuff << '\'';
						break;
						case 'u': case 'U': {
                            // \uXXXX or \UXXXXXXXX unicode code point
                            int digits = (c == 'u') ? 4 : 8;
                            uint32_t codepoint = 0;
                            bool valid = true;
                            for(int _d = 0; _d < digits; _d++) {
                                char hc = source.read_char();
                                if(!is_hex(hc)) { valid = false; source.put_char(); break; }
                                codepoint = (codepoint << 4) | (uint32_t)hex2num(hc);
                            }
                            if(valid) {
                                // Encode as UTF-8
                                if(codepoint < 0x80) {
                                    strbuff << (char)codepoint;
                                } else if(codepoint < 0x800) {
                                    strbuff << (char)(0xC0|(codepoint>>6));
                                    strbuff << (char)(0x80|(codepoint&0x3F));
                                } else if(codepoint < 0x10000) {
                                    strbuff << (char)(0xE0|(codepoint>>12));
                                    strbuff << (char)(0x80|((codepoint>>6)&0x3F));
                                    strbuff << (char)(0x80|(codepoint&0x3F));
                                } else {
                                    strbuff << (char)(0xF0|(codepoint>>18));
                                    strbuff << (char)(0x80|((codepoint>>12)&0x3F));
                                    strbuff << (char)(0x80|((codepoint>>6)&0x3F));
                                    strbuff << (char)(0x80|(codepoint&0x3F));
                                }
                            } else {
                                strbuff << '\\' << c; // leave as-is on invalid escape
                            }
                            break;
                        }
						case 'N': {
                            // \N{EM DASH}: the character of that name, as in
                            // Python (round 77; NyUniNames.hpp). An unknown
                            // name is a SyntaxError, as there.
                            if(source.peek_char() != '{') { strbuff << '\\' << c; break; }
                            source.read_char();
                            std::string nm;
                            char nc;
                            while((nc = source.peek_char()) != '}' && nc != '\0' && nc != '\n' && nc != first && nm.size() < 128) {
                                source.read_char();
                                nm += nc;
                            }
                            uint32_t codepoint = 0;
                            if(nc == '}' && ::nyuni::lookup(nm, codepoint)) {
                                source.read_char();
                                if(codepoint < 0x80) {
                                    strbuff << (char)codepoint;
                                } else if(codepoint < 0x800) {
                                    strbuff << (char)(0xC0|(codepoint>>6));
                                    strbuff << (char)(0x80|(codepoint&0x3F));
                                } else if(codepoint < 0x10000) {
                                    strbuff << (char)(0xE0|(codepoint>>12));
                                    strbuff << (char)(0x80|((codepoint>>6)&0x3F));
                                    strbuff << (char)(0x80|(codepoint&0x3F));
                                } else {
                                    strbuff << (char)(0xF0|(codepoint>>18));
                                    strbuff << (char)(0x80|((codepoint>>12)&0x3F));
                                    strbuff << (char)(0x80|((codepoint>>6)&0x3F));
                                    strbuff << (char)(0x80|(codepoint&0x3F));
                                }
                            } else {
                                throw nython::exception::SyntaxError(
                                    Location(source.location.row, source.location.column, source.fileName()),
                                    nc == '}' ? "(unicode error) 'unicodeescape' codec can't decode bytes: unknown Unicode character name"
                                              : "(unicode error) 'unicodeescape' codec can't decode bytes: malformed \\N character escape");
                            }
                            break;
                        }
						case 'x': case 'X': {
                            // \xHH: the code point U+00HH, as in Python ("\xe9"
                            // is "é"; it used to be the raw byte 0xE9, which is
                            // not UTF-8 - b"\xe9" is the byte).
                            char h1 = source.read_char();
                            char h2 = source.read_char();
                            if(is_hex(h1) && is_hex(h2)) {
                                uint32_t cp = (uint32_t)((hex2num(h1)<<4)|hex2num(h2));
                                if(cp < 0x80) strbuff << (char)cp;
                                else { strbuff << (char)(0xC0|(cp>>6)); strbuff << (char)(0x80|(cp&0x3F)); }
                            } else {
                                strbuff << '\\' << c;
                                if(!is_hex(h1)) source.put_char();
                                else source.put_char();
                            }
                            break;
                        }
						case '\0': {
                            this->unexpectedChar();
                            break;
                        }
						case '0': case '1': case '2': case '3': case '4': case '5': case '6': case '7': {
                            // \ooo: up to three octal digits, a code point
                            uint32_t cp = (uint32_t)(c - '0');
                            for(int k = 0; k < 2; k++) {
                                char o = source.peek_char();
                                if(o < '0' || o > '7') break;
                                source.read_char();
                                cp = cp * 8 + (uint32_t)(o - '0');
                            }
                            if(cp < 0x80) strbuff << (char)cp;
                            else { strbuff << (char)(0xC0|(cp>>6)); strbuff << (char)(0x80|(cp&0x3F)); }
                            break;
                        }
						case '\n':
                            // a backslash at the end of a line continues it
                            break;
						default:
						    // an unknown escape keeps its backslash, as in Python
						    strbuff << '\\' << c;
						break;
					}
				}
			}
		}
	}
    this->token.value = strbuff.str();
    // round 80: in a Python-mode file a quoted string's ${...} is its text
    // (backtick template strings still interpolate)
    make_token(TokenType::String,TokenKind::String,(python_strings && first != '`') ? TokenClass::Default : TokenClass::Literal);
}

void Lexer::consume_right_shift() {
    switch(source.peek_char()) {
        case '=':
            this->token.value = ">>=";
            source.read_char();
            make_token(TokenType::ShiftAssign,TokenKind::RightShiftEqual, TokenClass::Operator);
        break;
        case '>':
            source.read_char();
            switch(source.peek_char()) {
                case '=':
                    source.read_char();
                    this->token.value = ">>>=";
                    make_token(TokenType::ShiftRightAssign,TokenKind::ShiftEqual, TokenClass::Assignment);
                break;
                default:
                    this->token.value = ">>>";
                    make_token(TokenType::Shift,TokenKind::Shift, TokenClass::Operator);
                break;
            }
        break;
        default:
            this->token.value = ">>";
            make_token(TokenType::ShiftRight,TokenKind::RightShift,TokenClass::Operator);
        break;
    }
}

void Lexer::consume_left_shift() {
    switch(source.peek_char()) {
        case '=':
            this->token.value = "<<=";
            source.read_char();
            make_token(TokenType::ShiftLeftAssign,TokenKind::LeftShiftEqual, TokenClass::Assignment);
        break;
        default:
            this->token.value = "<<";
            make_token(TokenType::ShiftLeft,TokenKind::LeftShift,TokenClass::Operator);
        break;
    }
}

void Lexer::consume_comment() {
    std::stringstream sstr;
    do{
        sstr << source.read_char();
        if(source.current_char == '\0') break;
    }while(source.current_char != '\n');
    // Put the newline back so the main loop can process it as a NewLine token
    // with correct indentation handling. Without this, the \n after a comment
    // is swallowed and the next line's indentation is lost.
    if(source.current_char == '\n') source.put_char();
    token.value.append(sstr.str());
    make_token(TokenType::Comment,TokenKind::Comment,TokenClass::Default);
}

void Lexer::consume_multiline_comment() {
    int level = 1;
    char c    = -1;
    char c0   = -1;
    bool ok   = false;
    std::stringstream sstr;
    c = source.read_char();
    sstr <<  c;
    while(!source.isAtEnd()) {
        c0 = c;
        c = source.read_char();
        sstr <<  c;
        if(c0 == '*' && c == '/') {
            level--;
            if(level == 0) {
                ok = true;
                break;
            }
        } else if(c0 == '/' && c == '*') {
            level++;
        }
    }
    if(!ok) {
        Token tk = { {TokenType::LineContinuationError,TokenKind::Error,TokenClass::Default},
            {"Invalid Multiple Line Comments"},
            source.location
        };
        logger << Log(
            LogType::error,
            "Invalid Multiple Line Comments",
            source.location.row,
            source.location.column
        );
        token.value.append(sstr.str());
        tk.value.append(token.value);
        token = tk;
        add_info_item(LexerInfoLevel::Error,token);
        errors++;
    }else {
        token.value.append(sstr.str());
        make_token(TokenType::Comment,TokenKind::Comment,TokenClass::Default);
    }
}

bool Lexer::add_indent_error(bool dedent) {
    errors++;
    Token token = {
		{dedent ? TokenType::DedentationError : TokenType::IndentationError, TokenKind::Error, TokenClass::Default},
		dedent ? "Dedentation Error" : "Indentation Error",
		source.location
	};
	tokens.push_back(token);
	add_info_item(LexerInfoLevel::Error,token);
	logger << Log(
        LogType::error,
        dedent ? "Dedentation Error" : "Indentation Error",
        source.location.row,
        source.location.column
    );
	return false;
}

void Lexer::add_info_item(LexerInfoLevel level, Token const & t) {
	Token tk     = t;
	tk._location = source.location;
	info.push_back({tk, level,{}});
}

Token Lexer::make_invalid(char const * begin, char const * end, TokenType id, TokenKind kind, TokenClass cls) {
	return{ {id, kind, cls}, std::string(begin, end), source.location};
}

void Lexer::statistics() {
    printf("Lexer Statistics:\n");
	fmt::print("{}", logger);
	printf("\n%d lexing errors\n", errors);
	printf("%d lexing warnings\n", warnings);
}

}




bool nython::lexer::Lexer::hasErrors() {
    return errors > 0;
}


#pragma GCC diagnostic pop
