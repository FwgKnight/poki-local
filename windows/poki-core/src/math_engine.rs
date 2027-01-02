//! Deterministic offline math engine (turn 10). Status: IMPLEMENTED_UNVERIFIED.
//! No network and no external dependency. Exact rational arithmetic with checked i64 overflow.
//! Shared test vectors: shared/contracts/math-vectors.json (also used by the Swift engine).

use std::fmt;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MathError {
    DivisionByZero,
    Overflow,
    BadInput,
    IncompatibleUnits,
    NoSolution,
    EveryNumber,
}

impl MathError {
    pub fn message(self) -> &'static str {
        match self {
            MathError::DivisionByZero => "Cannot divide by zero.",
            MathError::Overflow => "The number is too large.",
            MathError::BadInput => "That is not a calculation I can read.",
            MathError::IncompatibleUnits => "Cannot convert those units.",
            MathError::NoSolution => "No solution.",
            MathError::EveryNumber => "Every number works.",
        }
    }
}

impl fmt::Display for MathError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.message())
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MathResult {
    pub exact_value: String,
    pub decimal_value: String,
    pub working: Vec<String>,
    pub verified: bool,
    pub kind: &'static str,
    pub exact: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Fraction {
    pub num: i64,
    pub den: i64,
}

fn gcd(mut a: i64, mut b: i64) -> i64 {
    a = a.saturating_abs();
    b = b.saturating_abs();
    while b != 0 {
        let r = a % b;
        a = b;
        b = r;
    }
    if a == 0 { 1 } else { a }
}

impl Fraction {
    pub const ZERO: Fraction = Fraction { num: 0, den: 1 };
    pub const ONE: Fraction = Fraction { num: 1, den: 1 };

    fn new(num: i64, den: i64) -> Option<Fraction> {
        if den == 0 { return None; }
        let mut n = num;
        let mut d = den;
        if d < 0 {
            if n == i64::MIN { return None; }
            n = -n;
            d = -d;
        }
        if n == 0 { return Some(Fraction::ZERO); }
        if n == i64::MIN { return None; }
        let g = gcd(n.abs(), d);
        Some(Fraction { num: n / g, den: d / g })
    }

    pub fn integer(value: i64) -> Fraction {
        Fraction { num: value, den: 1 }
    }

    pub fn parse(token: &str) -> Option<Fraction> {
        let text = token.trim();
        if text.is_empty() { return None; }
        if let Some((left, right)) = text.split_once('/') {
            return Fraction::new(left.parse::<i64>().ok()?, right.parse::<i64>().ok()?);
        }
        let (negative, body) = match text.strip_prefix('-') {
            Some(rest) => (true, rest),
            None => (false, text),
        };
        let mut parts = body.split('.');
        let whole_text = parts.next()?;
        let frac_text = parts.next();
        if parts.next().is_some() { return None; }
        if whole_text.is_empty() && frac_text.map_or(true, |f| f.is_empty()) { return None; }
        let whole: i64 = if whole_text.is_empty() { 0 } else { whole_text.parse().ok()? };
        let mut scale: i64 = 1;
        let mut frac: i64 = 0;
        if let Some(digits) = frac_text {
            if digits.is_empty() || digits.len() > 9 || !digits.bytes().all(|b| b.is_ascii_digit()) { return None; }
            for _ in digits.chars() { scale = scale.checked_mul(10)?; }
            frac = digits.parse().ok()?;
        }
        let total = whole.checked_mul(scale)?.checked_add(frac)?;
        if total == i64::MIN { return None; }
        Fraction::new(if negative { -total } else { total }, scale)
    }

    pub fn exact_string(&self) -> String {
        if self.den == 1 { format!("{}", self.num) } else { format!("{}/{}", self.num, self.den) }
    }

    fn decimal_places(&self) -> usize {
        let mut d = self.den;
        let mut twos = 0usize;
        let mut fives = 0usize;
        while d % 2 == 0 { d /= 2; twos += 1; }
        while d % 5 == 0 { d /= 5; fives += 1; }
        if d == 1 { twos.max(fives) } else { 0 }
    }

    pub fn decimal_string(&self) -> String {
        if self.den == 1 { return format!("{}", self.num); }
        let places = self.decimal_places();
        let mut d = self.den;
        while d % 2 == 0 { d /= 2; }
        while d % 5 == 0 { d /= 5; }
        if (d == 1 && places <= 6) || self.den <= 1_000_000 {
            return format_fraction(self.num, self.den, 6, true);
        }
        let value = self.num as f64 / self.den as f64;
        let text = format!("{:.6}", value);
        if text.contains('.') {
            let trimmed = text.trim_end_matches('0').trim_end_matches('.');
            trimmed.to_string()
        } else { text }
    }

    pub fn add(a: Fraction, b: Fraction) -> Option<Fraction> {
        let g = gcd(a.den, b.den);
        let a_mul = b.den / g;
        let b_mul = a.den / g;
        let x = a.num.checked_mul(a_mul)?;
        let y = b.num.checked_mul(b_mul)?;
        let n = x.checked_add(y)?;
        let d = a.den.checked_mul(a_mul)?;
        Fraction::new(n, d)
    }

    pub fn negate(a: Fraction) -> Option<Fraction> {
        if a.num == i64::MIN { return None; }
        Fraction::new(-a.num, a.den)
    }

    pub fn subtract(a: Fraction, b: Fraction) -> Option<Fraction> {
        Fraction::add(a, Fraction::negate(b)?)
    }

    pub fn multiply(a: Fraction, b: Fraction) -> Option<Fraction> {
        if a.num == i64::MIN || b.num == i64::MIN { return None; }
        let g1 = gcd(a.num.abs(), b.den);
        let g2 = gcd(b.num.abs(), a.den);
        let n = (a.num / g1).checked_mul(b.num / g2)?;
        let d = (a.den / g2).checked_mul(b.den / g1)?;
        Fraction::new(n, d)
    }

    pub fn divide(a: Fraction, b: Fraction) -> Option<Fraction> {
        if b.num == 0 || a.num == i64::MIN || b.num == i64::MIN { return None; }
        let g1 = gcd(a.num.abs(), b.num.abs());
        let g2 = gcd(a.den, b.den);
        let n = (a.num / g1).checked_mul(b.den / g2)?;
        let d = (a.den / g2).checked_mul(b.num / g1)?;
        Fraction::new(n, d)
    }

    pub fn power(base: Fraction, exponent: i32) -> Option<Fraction> {
        if exponent.unsigned_abs() > 63 { return None; }
        if exponent == 0 { return Some(Fraction::ONE); }
        if exponent < 0 {
            let inverted = Fraction::new(base.den, base.num)?;
            return Fraction::power(inverted, -exponent);
        }
        let mut result = Fraction::ONE;
        let mut factor = base;
        let mut e = exponent;
        while e > 0 {
            if e % 2 == 1 {
                result = Fraction::multiply(result, factor)?;
            }
            e /= 2;
            if e > 0 {
                factor = Fraction::multiply(factor, factor)?;
            }
        }
        Some(result)
    }

    pub fn exact_square_root(value: Fraction) -> Option<Fraction> {
        if value.num < 0 { return None; }
        fn isqrt(n: i64) -> Option<i64> {
            if n == 0 { return Some(0); }
            let mut x = (n as f64).sqrt() as i64;
            while x > 0 && x > n / x { x -= 1; }
            while (x + 1) <= n / (x + 1) { x += 1; }
            if x.checked_mul(x) == Some(n) { Some(x) } else { None }
        }
        Some(Fraction::new(isqrt(value.num)?, isqrt(value.den)?)?)
    }
}

fn format_fraction(num: i64, den: i64, places: usize, trim: bool) -> String {
    let mut scale: i64 = 1;
    for _ in 0..places { scale *= 10; }
    let negative = num < 0;
    let abs_num = if negative {
        match num.checked_neg() { Some(v) => v, None => return format!("{:.1$}", num as f64 / den as f64, places) }
    } else { num };
    if let Some(product) = abs_num.checked_mul(scale) {
        let scaled = product / den;
        let rounded = if product % den >= den / 2 { scaled + 1 } else { scaled };
        let whole = rounded / scale;
        let frac = rounded % scale;
        let mut text = format!("{}{}", if negative && rounded != 0 { "-" } else { "" }, whole);
        if places > 0 {
            let mut frac_text = format!("{:0width$}", frac, width = places);
            if trim {
                while frac_text.ends_with('0') { frac_text.pop(); }
                if !frac_text.is_empty() { text.push('.'); text.push_str(&frac_text); }
            } else {
                text.push('.');
                text.push_str(&frac_text);
            }
        }
        text
    } else {
        let text = format!("{:.1$}", num as f64 / den as f64, places);
        if trim { text.trim_end_matches('0').trim_end_matches('.').to_string() } else { text }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Node {
    Num(Fraction),
    Add(Box<Node>, Box<Node>),
    Sub(Box<Node>, Box<Node>),
    Mul(Box<Node>, Box<Node>),
    Div(Box<Node>, Box<Node>),
    Pow(Box<Node>, i32),
    Percent(Box<Node>),
    Sqrt(Box<Node>),
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct Token {
    text: String,
    is_number: bool,
}

fn replace_word(text: &str, word: &str, symbol: &str) -> String {
    let bytes = text.as_bytes();
    let w = word.as_bytes();
    let mut out = String::new();
    let mut i = 0;
    while i < bytes.len() {
        if i + w.len() <= bytes.len() && &bytes[i..i + w.len()] == w {
            let left_ok = i == 0 || !(bytes[i - 1].is_ascii_alphanumeric());
            let right_ok = i + w.len() == bytes.len() || !(bytes[i + w.len()].is_ascii_alphanumeric());
            if left_ok && right_ok {
                out.push_str(symbol);
                i += w.len();
                continue;
            }
        }
        let ch = text[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    out
}

fn normalize(raw: &str) -> String {
    let mut text = raw.trim().to_string();
    if let Some(rest) = text.strip_prefix("/chat ") {
        text = rest.to_string();
    }
    while text.ends_with('?') || text.ends_with('？') { text.pop(); }
    text = text.trim().to_lowercase();
    for prefix in ["what is ", "what's ", "whats ", "calculate ", "compute ", "how much is ", "work out "] {
        if let Some(rest) = text.strip_prefix(prefix) {
            text = rest.to_string();
            break;
        }
    }
    if let Some(rest) = text.strip_prefix("what is ") { text = rest.to_string(); }
    text = text.replace('×', "*").replace('÷', "/").replace('−', "-").replace("**", "^");
    for (phrase, symbol) in [
        ("to the power of", "^"), ("multiplied by", "*"), ("divided by", "/"),
        ("square root of", "sqrt"), ("percent of", "% of"), ("percent", "%"),
        ("plus", "+"), ("minus", "-"), ("times", "*"), ("squared", "^2"), ("cubed", "^3"),
    ] {
        text = replace_word(&text, phrase, symbol);
    }
    text = replace_word(&text, "over", "/");
    if !text.contains('=') {
        text = replace_operator_x(&text);
    }
    text.replace(' ', "")
}

fn replace_operator_x(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    let mut out = String::new();
    let mut i = 0;
    while i < chars.len() {
        let ch = chars[i];
        if ch == 'x' {
            // Skip spaces to the left.
            let mut j = i;
            let mut left = ' ';
            while j > 0 {
                j -= 1;
                if !chars[j].is_whitespace() { left = chars[j]; break; }
            }
            let mut k = i + 1;
            while k < chars.len() && chars[k].is_whitespace() { k += 1; }
            let right = if k < chars.len() { chars[k] } else { ' ' };
            let left_ok = left.is_ascii_digit() || left == ')' || left == '%';
            let right_ok = right.is_ascii_digit() || right == '(';
            if left_ok && right_ok {
                // Remove trailing spaces already written and skip spaces on the right.
                while out.ends_with(' ') { out.pop(); }
                out.push('*');
                i = k;
                continue;
            }
        }
        out.push(ch);
        i += 1;
    }
    out
}

fn tokenize(text: &str) -> Result<Vec<Token>, MathError> {
    let chars: Vec<char> = text.chars().collect();
    let mut tokens: Vec<Token> = Vec::new();
    let mut number = String::new();
    let mut i = 0;
    while i < chars.len() {
        let ch = chars[i];
        if ch.is_ascii_digit() || ch == '.' {
            number.push(ch);
            i += 1;
            continue;
        }
        if !number.is_empty() {
            tokens.push(Token { text: std::mem::take(&mut number), is_number: true });
        }
        if ch.is_whitespace() { i += 1; continue; }
        if "+-*/^()%".contains(ch) {
            tokens.push(Token { text: ch.to_string(), is_number: false });
            i += 1;
            continue;
        }
        if ch.is_ascii_alphabetic() {
            let mut word = String::new();
            while i < chars.len() && chars[i].is_ascii_alphabetic() {
                word.push(chars[i]);
                i += 1;
            }
            if word == "sqrt" { tokens.push(Token { text: word, is_number: false }); continue; }
            if word == "of" { tokens.push(Token { text: "*".to_string(), is_number: false }); continue; }
            return Err(MathError::BadInput);
        }
        return Err(MathError::BadInput);
    }
    if !number.is_empty() {
        tokens.push(Token { text: number, is_number: true });
    }
    if tokens.is_empty() { return Err(MathError::BadInput); }
    Ok(tokens)
}

struct Parser {
    tokens: Vec<Token>,
    index: usize,
}

impl Parser {
    fn at_end(&self) -> bool { self.index >= self.tokens.len() }
    fn current(&self) -> Option<&Token> { self.tokens.get(self.index) }
    fn consume(&mut self, text: &str) -> bool {
        if self.current().map(|t| t.text.as_str()) == Some(text) {
            self.index += 1;
            true
        } else { false }
    }

    fn parse_expression(&mut self) -> Result<(Node, &'static str), MathError> {
        let (mut node, mut kind) = self.parse_term()?;
        while let Some(token) = self.current() {
            let op = token.text.clone();
            if op != "+" && op != "-" { break; }
            self.index += 1;
            let (right, right_kind) = self.parse_term()?;
            node = if op == "+" { Node::Add(Box::new(node), Box::new(right)) } else { Node::Sub(Box::new(node), Box::new(right)) };
            if kind == "percentage" && right_kind == "percentage" { kind = "percentage"; }
        }
        Ok((node, kind))
    }

    fn parse_term(&mut self) -> Result<(Node, &'static str), MathError> {
        let (mut node, mut kind) = self.parse_power()?;
        while let Some(token) = self.current() {
            let op = token.text.clone();
            if op != "*" && op != "/" { break; }
            self.index += 1;
            let (right, right_kind) = self.parse_power()?;
            node = if op == "*" { Node::Mul(Box::new(node), Box::new(right)) } else { Node::Div(Box::new(node), Box::new(right)) };
            if kind == "percentage" || right_kind == "percentage" { kind = "percentage"; }
        }
        Ok((node, kind))
    }

    fn parse_power(&mut self) -> Result<(Node, &'static str), MathError> {
        let (mut node, mut kind) = self.parse_unary()?;
        if self.consume("^") {
            let exponent = match self.current() {
                Some(t) if t.is_number => t.text.parse::<i32>().map_err(|_| MathError::BadInput)?,
                _ => return Err(MathError::BadInput),
            };
            if exponent.unsigned_abs() > 63 { return Err(MathError::BadInput); }
            self.index += 1;
            node = Node::Pow(Box::new(node), exponent);
            kind = "power";
        }
        Ok((node, kind))
    }

    fn parse_unary(&mut self) -> Result<(Node, &'static str), MathError> {
        if self.consume("-") {
            let (inner, kind) = self.parse_unary()?;
            return Ok((Node::Mul(Box::new(Node::Num(Fraction::integer(-1))), Box::new(inner)), kind));
        }
        if self.consume("+") { return self.parse_unary(); }
        self.parse_postfix()
    }

    fn parse_postfix(&mut self) -> Result<(Node, &'static str), MathError> {
        let (mut node, mut kind) = self.parse_primary()?;
        while self.consume("%") {
            node = Node::Percent(Box::new(node));
            kind = "percentage";
        }
        Ok((node, kind))
    }

    fn parse_primary(&mut self) -> Result<(Node, &'static str), MathError> {
        let token = match self.current() {
            Some(t) => t.clone(),
            None => return Err(MathError::BadInput),
        };
        if token.is_number {
            self.index += 1;
            let value = Fraction::parse(&token.text).ok_or(MathError::Overflow)?;
            let kind = if value.den == 1 { "arithmetic" } else { "fraction" };
            return Ok((Node::Num(value), kind));
        }
        if token.text == "(" {
            self.index += 1;
            let (node, kind) = self.parse_expression()?;
            if !self.consume(")") { return Err(MathError::BadInput); }
            return Ok((node, kind));
        }
        if token.text == "sqrt" {
            self.index += 1;
            if !self.consume("(") { return Err(MathError::BadInput); }
            let (node, _) = self.parse_expression()?;
            if !self.consume(")") { return Err(MathError::BadInput); }
            return Ok((Node::Sqrt(Box::new(node)), "root"));
        }
        Err(MathError::BadInput)
    }
}

fn evaluate(node: &Node) -> Result<Fraction, MathError> {
    match node {
        Node::Num(value) => Ok(*value),
        Node::Add(a, b) => Fraction::add(evaluate(a)?, evaluate(b)?).ok_or(MathError::Overflow),
        Node::Sub(a, b) => Fraction::subtract(evaluate(a)?, evaluate(b)?).ok_or(MathError::Overflow),
        Node::Mul(a, b) => Fraction::multiply(evaluate(a)?, evaluate(b)?).ok_or(MathError::Overflow),
        Node::Div(a, b) => {
            let right = evaluate(b)?;
            if right.num == 0 { return Err(MathError::DivisionByZero); }
            Fraction::divide(evaluate(a)?, right).ok_or(MathError::Overflow)
        }
        Node::Pow(a, exponent) => Fraction::power(evaluate(a)?, *exponent).ok_or(MathError::Overflow),
        Node::Percent(a) => {
            Fraction::divide(evaluate(a)?, Fraction::integer(100)).ok_or(MathError::Overflow)
        }
        Node::Sqrt(a) => {
            let value = evaluate(a)?;
            if value.num < 0 { return Err(MathError::BadInput); }
            if let Some(exact) = Fraction::exact_square_root(value) { return Ok(exact); }
            let value_double = value.num as f64 / value.den as f64;
            let approx = (value_double.sqrt() * 1_000_000.0).round() / 1_000_000.0;
            Fraction::parse(&format!("{:.6}", approx)).ok_or(MathError::BadInput)
        }
    }
}

fn verify(node: &Node, value: Fraction) -> bool {
    match node {
        Node::Num(n) => *n == value,
        Node::Add(a, b) => {
            let (left, right) = match (evaluate(a), evaluate(b)) { (Ok(l), Ok(r)) => (l, r), _ => return false };
            Fraction::subtract(value, right) == Some(left) && Fraction::subtract(value, left) == Some(right)
        }
        Node::Sub(a, b) => {
            let (left, right) = match (evaluate(a), evaluate(b)) { (Ok(l), Ok(r)) => (l, r), _ => return false };
            Fraction::add(value, right) == Some(left)
        }
        Node::Mul(a, b) => {
            let (left, right) = match (evaluate(a), evaluate(b)) { (Ok(l), Ok(r)) => (l, r), _ => return false };
            if right.num != 0 && Fraction::divide(value, right) != Some(left) { return false; }
            if left.num != 0 && Fraction::divide(value, left) != Some(right) { return false; }
            true
        }
        Node::Div(a, b) => {
            let (left, right) = match (evaluate(a), evaluate(b)) { (Ok(l), Ok(r)) => (l, r), _ => return false };
            Fraction::multiply(value, right) == Some(left)
        }
        Node::Pow(a, exponent) => {
            let base = match evaluate(a) { Ok(v) => v, Err(_) => return false };
            if *exponent >= 0 && *exponent <= 32 {
                let mut product = Fraction::ONE;
                for _ in 0..*exponent {
                    product = match Fraction::multiply(product, base) { Some(v) => v, None => return false };
                }
                return product == value;
            }
            Fraction::power(value, 1) == Some(value)
        }
        Node::Percent(a) => {
            let inner = match evaluate(a) { Ok(v) => v, Err(_) => return false };
            Fraction::multiply(value, Fraction::integer(100)) == Some(inner)
        }
        Node::Sqrt(a) => {
            let inner = match evaluate(a) { Ok(v) => v, Err(_) => return false };
            value.num >= 0 && Fraction::multiply(value, value) == Some(inner)
        }
    }
}

fn decimal_is_exact(value: Fraction) -> bool {
    let mut d = value.den;
    while d % 2 == 0 { d /= 2; }
    while d % 5 == 0 { d /= 5; }
    d == 1
}

fn pretty(normalized: &str) -> String {
    normalized.replace('*', "×").replace('/', "÷")
}

fn unit_table() -> Vec<(&'static str, Fraction, &'static str)> {
    vec![
        ("mm", Fraction::new(1, 1000).unwrap(), "length"),
        ("millimeter", Fraction::new(1, 1000).unwrap(), "length"),
        ("millimeters", Fraction::new(1, 1000).unwrap(), "length"),
        ("cm", Fraction::new(1, 100).unwrap(), "length"),
        ("centimeter", Fraction::new(1, 100).unwrap(), "length"),
        ("centimeters", Fraction::new(1, 100).unwrap(), "length"),
        ("m", Fraction::ONE, "length"),
        ("meter", Fraction::ONE, "length"),
        ("meters", Fraction::ONE, "length"),
        ("km", Fraction::new(1000, 1).unwrap(), "length"),
        ("kilometer", Fraction::new(1000, 1).unwrap(), "length"),
        ("kilometers", Fraction::new(1000, 1).unwrap(), "length"),
        ("in", Fraction::new(254, 10_000).unwrap(), "length"),
        ("inch", Fraction::new(254, 10_000).unwrap(), "length"),
        ("inches", Fraction::new(254, 10_000).unwrap(), "length"),
        ("ft", Fraction::new(3048, 10_000).unwrap(), "length"),
        ("foot", Fraction::new(3048, 10_000).unwrap(), "length"),
        ("feet", Fraction::new(3048, 10_000).unwrap(), "length"),
        ("yd", Fraction::new(9144, 10_000).unwrap(), "length"),
        ("yard", Fraction::new(9144, 10_000).unwrap(), "length"),
        ("yards", Fraction::new(9144, 10_000).unwrap(), "length"),
        ("mi", Fraction::new(1_609_344, 1_000).unwrap(), "length"),
        ("mile", Fraction::new(1_609_344, 1_000).unwrap(), "length"),
        ("miles", Fraction::new(1_609_344, 1_000).unwrap(), "length"),
        ("mg", Fraction::new(1, 1000).unwrap(), "mass"),
        ("milligram", Fraction::new(1, 1000).unwrap(), "mass"),
        ("milligrams", Fraction::new(1, 1000).unwrap(), "mass"),
        ("g", Fraction::ONE, "mass"),
        ("gram", Fraction::ONE, "mass"),
        ("grams", Fraction::ONE, "mass"),
        ("kg", Fraction::new(1000, 1).unwrap(), "mass"),
        ("kilogram", Fraction::new(1000, 1).unwrap(), "mass"),
        ("kilograms", Fraction::new(1000, 1).unwrap(), "mass"),
        ("oz", Fraction::new(45_359_237, 1_600_000).unwrap(), "mass"),
        ("ounce", Fraction::new(45_359_237, 1_600_000).unwrap(), "mass"),
        ("ounces", Fraction::new(45_359_237, 1_600_000).unwrap(), "mass"),
        ("lb", Fraction::new(45_359_237, 100_000).unwrap(), "mass"),
        ("lbs", Fraction::new(45_359_237, 100_000).unwrap(), "mass"),
        ("pound", Fraction::new(45_359_237, 100_000).unwrap(), "mass"),
        ("pounds", Fraction::new(45_359_237, 100_000).unwrap(), "mass"),
        ("ms", Fraction::new(1, 1000).unwrap(), "time"),
        ("millisecond", Fraction::new(1, 1000).unwrap(), "time"),
        ("milliseconds", Fraction::new(1, 1000).unwrap(), "time"),
        ("s", Fraction::ONE, "time"),
        ("sec", Fraction::ONE, "time"),
        ("second", Fraction::ONE, "time"),
        ("seconds", Fraction::ONE, "time"),
        ("min", Fraction::new(60, 1).unwrap(), "time"),
        ("minute", Fraction::new(60, 1).unwrap(), "time"),
        ("minutes", Fraction::new(60, 1).unwrap(), "time"),
        ("h", Fraction::new(3600, 1).unwrap(), "time"),
        ("hr", Fraction::new(3600, 1).unwrap(), "time"),
        ("hour", Fraction::new(3600, 1).unwrap(), "time"),
        ("hours", Fraction::new(3600, 1).unwrap(), "time"),
        ("day", Fraction::new(86_400, 1).unwrap(), "time"),
        ("days", Fraction::new(86_400, 1).unwrap(), "time"),
        ("kb", Fraction::new(1000, 1).unwrap(), "data"),
        ("kilobyte", Fraction::new(1000, 1).unwrap(), "data"),
        ("kilobytes", Fraction::new(1000, 1).unwrap(), "data"),
        ("mb", Fraction::new(1_000_000, 1).unwrap(), "data"),
        ("megabyte", Fraction::new(1_000_000, 1).unwrap(), "data"),
        ("megabytes", Fraction::new(1_000_000, 1).unwrap(), "data"),
        ("gb", Fraction::new(1_000_000_000, 1).unwrap(), "data"),
        ("gigabyte", Fraction::new(1_000_000_000, 1).unwrap(), "data"),
        ("gigabytes", Fraction::new(1_000_000_000, 1).unwrap(), "data"),
    ]
}

fn find_unit(name: &str) -> Option<(Fraction, &'static str)> {
    unit_table().into_iter().find(|(n, _, _)| *n == name).map(|(_, f, d)| (f, d))
}

fn temp_name(name: &str) -> Option<&'static str> {
    match name {
        "c" | "celsius" => Some("c"),
        "f" | "fahrenheit" => Some("f"),
        "k" | "kelvin" => Some("k"),
        _ => None,
    }
}

fn to_celsius(value: Fraction, from: &str) -> Option<Fraction> {
    match from {
        "c" => Some(value),
        "f" => Fraction::multiply(Fraction::subtract(value, Fraction::integer(32))?, Fraction::new(5, 9)?),
        "k" => Fraction::subtract(value, Fraction::new(27_315, 100)?),
        _ => None,
    }
}

fn from_celsius(celsius: Fraction, to: &str) -> Option<Fraction> {
    match to {
        "c" => Some(celsius),
        "f" => Fraction::add(Fraction::multiply(celsius, Fraction::new(9, 5)?)?, Fraction::integer(32)),
        "k" => Fraction::add(celsius, Fraction::new(27_315, 100)?),
        _ => None,
    }
}

/// Splits "<number><letters><to|in><letters>". Spaces are already removed, so the
/// separator is found by trying each split where both sides are known unit or temperature names.
fn split_quantity(normalized: &str) -> Option<(Fraction, String, String)> {
    let chars: Vec<char> = normalized.chars().collect();
    let mut i = 0;
    while i < chars.len() && (chars[i].is_ascii_digit() || chars[i] == '.' || (i == 0 && chars[i] == '-')) { i += 1; }
    if i == 0 || i >= chars.len() { return None; }
    let value = Fraction::parse(&chars[..i].iter().collect::<String>())?;
    let word: String = chars[i..].iter().collect();
    if !word.chars().all(|c| c.is_ascii_alphabetic()) || word.len() < 4 { return None; }
    let bytes = word.as_bytes();
    for split in 1..word.len() - 2 {
        let sep = &word[split..split + 2];
        if sep != "to" && sep != "in" { continue; }
        let left = &word[..split];
        let right = &word[split + 2..];
        let left_known = temp_name(left).is_some() || find_unit(left).is_some();
        let right_known = temp_name(right).is_some() || find_unit(right).is_some();
        if left_known && right_known {
            let _ = bytes;
            return Some((value, left.to_string(), right.to_string()));
        }
    }
    None
}

fn solve_unit(_raw: &str, normalized: &str) -> Option<Result<MathResult, MathError>> {
    let (value, from_raw, to_raw) = split_quantity(normalized)?;
    if let (Some(from), Some(to)) = (temp_name(&from_raw), temp_name(&to_raw)) {
        let celsius = match to_celsius(value, from) { Some(v) => v, None => return Some(Err(MathError::Overflow)) };
        let result = match from_celsius(celsius, to) { Some(v) => v, None => return Some(Err(MathError::Overflow)) };
        let back = to_celsius(result, to).and_then(|c| from_celsius(c, from));
        let verified = back == Some(value);
        let working = vec![
            format!("{} {} = {} {}", value.exact_string(), from.to_uppercase(), result.decimal_string(), to.to_uppercase()),
            format!("Checked: {}", if verified { "yes" } else { "no" }),
        ];
        return Some(Ok(MathResult {
            exact_value: result.exact_string(), decimal_value: result.decimal_string(),
            working, verified, kind: "unit", exact: true,
        }));
    }
    let from_unit = find_unit(&from_raw);
    let to_unit = find_unit(&to_raw);
    if from_unit.is_none() && to_unit.is_none() { return None; }
    let ((from_base, from_dim), (to_base, to_dim)) = match (from_unit, to_unit) {
        (Some(f), Some(t)) => (f, t),
        _ => return Some(Err(MathError::IncompatibleUnits)),
    };
    if from_dim != to_dim { return Some(Err(MathError::IncompatibleUnits)); }
    let base = match Fraction::multiply(value, from_base) { Some(v) => v, None => return Some(Err(MathError::Overflow)) };
    let result = match Fraction::divide(base, to_base) { Some(v) => v, None => return Some(Err(MathError::Overflow)) };
    let back_base = match Fraction::multiply(result, to_base) { Some(v) => v, None => return Some(Err(MathError::Overflow)) };
    let back = match Fraction::divide(back_base, from_base) { Some(v) => v, None => return Some(Err(MathError::Overflow)) };
    let verified = back == value;
    let working = vec![
        format!("{} {} = {} {}", value.exact_string(), from_raw, result.decimal_string(), to_raw),
        format!("Checked: {}", if verified { "yes" } else { "no" }),
    ];
    Some(Ok(MathResult {
        exact_value: result.exact_string(), decimal_value: result.decimal_string(),
        working, verified, kind: "unit", exact: true,
    }))
}

fn parse_linear(side: &str) -> Option<(Fraction, Fraction)> {
    let text = side.trim();
    if text.is_empty() { return None; }
    let prefixed = format!("+{}", text);
    let chars: Vec<char> = prefixed.chars().collect();
    let mut a = Fraction::ZERO;
    let mut b = Fraction::ZERO;
    let mut i = 0;
    while i < chars.len() {
        let sign = match chars[i] {
            '+' => 1i64,
            '-' => -1i64,
            _ => return None,
        };
        i += 1;
        let start = i;
        while i < chars.len() && chars[i] != '+' && chars[i] != '-' { i += 1; }
        let term: String = chars[start..i].iter().collect();
        if term.is_empty() { return None; }
        let is_x = term.contains('x');
        let coefficient_text = if is_x { term.replace('x', "") } else { term.clone() };
        if is_x && coefficient_text.contains('x') { return None; }
        let coefficient_raw = if coefficient_text.is_empty() { "1".to_string() } else { coefficient_text };
        let coefficient = Fraction::parse(&coefficient_raw)?;
        let value = if sign < 0 { Fraction::negate(coefficient)? } else { coefficient };
        if is_x {
            a = Fraction::add(a, value)?;
        } else {
            b = Fraction::add(b, value)?;
        }
    }
    Some((a, b))
}

fn solve_linear(_raw: &str, normalized: &str) -> Result<MathResult, MathError> {
    let mut expression = normalized.to_string();
    if let Some(rest) = expression.strip_prefix("solve") { expression = rest.to_string(); }
    let sides: Vec<&str> = expression.split('=').collect();
    if sides.len() != 2 { return Err(MathError::BadInput); }
    let (left_a, left_b) = parse_linear(sides[0]).ok_or(MathError::BadInput)?;
    let (right_a, right_b) = parse_linear(sides[1]).ok_or(MathError::BadInput)?;
    let a = Fraction::subtract(left_a, right_a).ok_or(MathError::Overflow)?;
    let b = Fraction::subtract(right_b, left_b).ok_or(MathError::Overflow)?;
    if a.num == 0 {
        return Err(if b.num == 0 { MathError::EveryNumber } else { MathError::NoSolution });
    }
    let x = Fraction::divide(b, a).ok_or(MathError::Overflow)?;
    let left_value = Fraction::add(Fraction::multiply(left_a, x).ok_or(MathError::Overflow)?, left_b);
    let right_value = Fraction::add(Fraction::multiply(right_a, x).ok_or(MathError::Overflow)?, right_b);
    let verified = left_value.is_some() && left_value == right_value;
    let working = vec![
        pretty(&expression),
        format!("{} = {}", pretty(sides[0]), pretty(sides[1])),
        format!("x = {}", x.exact_string()),
        format!("Checked: {}", if verified { "yes" } else { "no" }),
    ];
    Ok(MathResult {
        exact_value: format!("x = {}", x.exact_string()),
        decimal_value: x.decimal_string(),
        working, verified, kind: "algebra", exact: true,
    })
}

pub fn solve(raw: &str) -> Result<MathResult, MathError> {
    let normalized = normalize(raw);
    if normalized.is_empty() { return Err(MathError::BadInput); }
    if normalized.contains('=') { return solve_linear(raw, &normalized); }
    let _ = raw;
    if let Some(unit) = solve_unit(raw, &normalized) { return unit; }
    let tokens = tokenize(&normalized)?;
    let mut parser = Parser { tokens, index: 0 };
    let (node, mut kind) = parser.parse_expression()?;
    if !parser.at_end() { return Err(MathError::BadInput); }
    let value = evaluate(&node)?;
    let verified = verify(&node, value);
    if kind == "arithmetic" && value.den != 1 { kind = "fraction"; }
    let mut working = vec![format!("{} = {}", pretty(&normalized), value.exact_string())];
    if value.den != 1 && !decimal_is_exact(value) && value.den <= 1_000_000 {
        working.push(format!("Decimal: ≈ {}", value.decimal_string()));
    }
    if kind == "root" && value.den > 1 {
        working.push("Rounded to 6 decimal places.".to_string());
    }
    working.push(format!("Checked: {}", if verified { "yes" } else { "no" }));
    let exact = verified;
    Ok(MathResult {
        exact_value: value.exact_string(),
        decimal_value: value.decimal_string(),
        working,
        verified,
        kind,
        exact,
    })
}

pub enum MathRoute {
    Math(MathResult),
    Automation,
    Chat,
}

const AUTOMATION_STARTS: [&str; 13] = [
    "open ", "launch ", "start ", "tap ", "swipe ", "type ", "press ", "click ", "scroll ", "send ",
    "search ", "play ", "install ",
];

pub fn looks_like_app_automation(raw: &str) -> bool {
    let lower = raw.trim().to_lowercase();
    if lower.starts_with("/act ") { return true; }
    let body = lower.strip_prefix("/chat ").unwrap_or(&lower);
    if body.contains("calculator app") { return true; }
    if AUTOMATION_STARTS.iter().any(|start| body.starts_with(start)) { return true; }
    body.contains("open calculator") || body.contains("launch calculator")
}

/// Same routing table as LocalMathRouter on iOS: explicit app automation first, any other short
/// calculation answered by the engine, everything else ordinary chat.
pub fn route(raw: &str) -> MathRoute {
    if looks_like_app_automation(raw) { return MathRoute::Automation; }
    let mut text = raw.trim().to_string();
    if let Some(rest) = text.strip_prefix("/chat ") { text = rest.to_string(); }
    match solve(&text) {
        Ok(result) => MathRoute::Math(result),
        Err(_) => MathRoute::Chat,
    }
}

pub fn primary_value(result: &MathResult) -> String {
    if result.kind == "algebra" { return result.exact_value.clone(); }
    if result.kind == "unit" { return result.decimal_value.clone(); }
    if result.exact_value == result.decimal_value { return result.exact_value.clone(); }
    if result.exact && result.exact_value.contains('/') {
        return format!("{} ({})", result.exact_value, result.decimal_value);
    }
    if result.decimal_value.is_empty() { result.exact_value.clone() } else { result.decimal_value.clone() }
}

pub fn answer(result: &MathResult) -> String {
    let mut lines = vec![primary_value(result), String::new(), "Working:".to_string()];
    lines.extend(result.working.iter().cloned());
    lines.push("Source: built-in math engine (no model arithmetic, no network).".to_string());
    lines.join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn field<'a>(line: &'a str, key: &str) -> Option<&'a str> {
        let marker = format!("\"{}\": \"", key);
        let start = line.find(&marker)? + marker.len();
        let rest = &line[start..];
        let end = rest.find('"')?;
        Some(&rest[..end])
    }

    fn bool_field(line: &str, key: &str) -> Option<bool> {
        let marker = format!("\"{}\": ", key);
        let start = line.find(&marker)? + marker.len();
        let rest = &line[start..];
        if rest.starts_with("true") { Some(true) } else if rest.starts_with("false") { Some(false) } else { None }
    }

    #[test]
    fn shared_vectors_agree_with_swift() {
        let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../shared/contracts/math-vectors.json");
        let text = std::fs::read_to_string(path).expect("shared math vectors file");
        let mut checked = 0;
        for line in text.lines() {
            let trimmed = line.trim();
            if !trimmed.starts_with("{\"input\"") { continue; }
            let input = field(trimmed, "input").expect("input");
            let expected_error = field(trimmed, "error");
            let expected = field(trimmed, "expected");
            let exact = bool_field(trimmed, "exact");
            let route_field = field(trimmed, "route");
            if let Some(route_name) = route_field {
                if route_name == "math" {
                    match route(input) {
                        MathRoute::Math(_) => {}
                        _ => panic!("vector {} should route to math", input),
                    }
                } else if route_name == "automation" {
                    match route(input) {
                        MathRoute::Automation => { checked += 1; continue; }
                        _ => panic!("vector {} should route to automation", input),
                    }
                }
            }
            let result = solve(input);
            if let Some(error) = expected_error {
                match result {
                    Err(e) => assert_eq!(e.message(), error, "error mismatch for {}", input),
                    Ok(r) => panic!("expected error {:?} for {} but got {:?}", error, input, r),
                }
            } else {
                let expected = expected.expect("expected value");
                let result = result.unwrap_or_else(|e| panic!("unexpected error {:?} for {}", e, input));
                assert!(result.exact_value == expected || result.decimal_value == expected,
                    "value mismatch for {}: exact {} decimal {} expected {}", input, result.exact_value, result.decimal_value, expected);
                if let Some(flag) = exact {
                    assert_eq!(result.exact, flag, "exact flag mismatch for {}", input);
                }
            }
            checked += 1;
        }
        assert!(checked >= 40, "expected at least 40 shared vectors, got {}", checked);
    }

    #[test]
    fn owner_cases_route_to_engine_and_automation_stays_automation() {
        for request in ["14 x 93?", "What is 14 multiplied by 93?", "/chat 14 x 93?"] {
            match route(request) {
                MathRoute::Math(result) => assert_eq!(result.exact_value, "1302", "owner case {}", request),
                _ => panic!("owner case {} did not route to math", request),
            }
        }
        for request in ["open Calculator", "Open Calculator", "/act open Calculator", "launch Calculator app"] {
            assert!(matches!(route(request), MathRoute::Automation), "{} must stay automation", request);
        }
        assert!(matches!(route("hello"), MathRoute::Chat));
    }
}
