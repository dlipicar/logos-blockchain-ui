.pragma library

// A LEZ deposit code is the base58 of the deposit's metadata, LEZ v0.4.1's borsh
// DepositMetadata. The bridge credits only these two shapes; anything else is a lost
// deposit, so it is refused before Review. The backend checks the same again.
//   01 00 00 + 32-byte key commitment   a public account (35 bytes)
//   01 01 + program (32) + seed (32)    a PDA (66 bytes)

const ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"

// Base58 to hex; "" when a character isn't base58.
function toHex(code) {
    const s = String(code || "").trim()
    if (s.length === 0) return ""
    let leadingZeros = 0
    while (leadingZeros < s.length && s[leadingZeros] === "1") leadingZeros++
    const digits = []   // bytes, least significant first
    for (let i = 0; i < s.length; i++) {
        let carry = ALPHABET.indexOf(s[i])
        if (carry < 0) return ""
        for (let j = 0; j < digits.length; j++) {
            carry += digits[j] * 58
            digits[j] = carry % 256
            carry = Math.floor(carry / 256)
        }
        while (carry > 0) {
            digits.push(carry % 256)
            carry = Math.floor(carry / 256)
        }
    }
    let hex = "00".repeat(leadingZeros)
    for (let i = digits.length - 1; i >= 0; i--)
        hex += (digits[i] < 16 ? "0" : "") + digits[i].toString(16)
    return hex
}

function isValid(code) {
    const hex = toHex(code)
    return (hex.length === 70 && hex.startsWith("010000"))
        || (hex.length === 132 && hex.startsWith("0101"))
}
