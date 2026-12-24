import { describe, it, expect } from "vitest";
import { numberToWordsIndian, rupeesInWords } from "../amount-words";

describe("numberToWordsIndian", () => {
  it("handles small numbers", () => {
    expect(numberToWordsIndian(0)).toBe("Zero");
    expect(numberToWordsIndian(7)).toBe("Seven");
    expect(numberToWordsIndian(15)).toBe("Fifteen");
    expect(numberToWordsIndian(40)).toBe("Forty");
    expect(numberToWordsIndian(99)).toBe("Ninety Nine");
    expect(numberToWordsIndian(105)).toBe("One Hundred Five");
  });
  it("uses lakh and crore grouping", () => {
    expect(numberToWordsIndian(1205)).toBe("One Thousand Two Hundred Five");
    expect(numberToWordsIndian(100000)).toBe("One Lakh");
    expect(numberToWordsIndian(2345678)).toBe("Twenty Three Lakh Forty Five Thousand Six Hundred Seventy Eight");
    expect(numberToWordsIndian(10000000)).toBe("One Crore");
    expect(numberToWordsIndian(1234567890)).toBe("One Hundred Twenty Three Crore Forty Five Lakh Sixty Seven Thousand Eight Hundred Ninety");
  });
});

describe("rupeesInWords", () => {
  it("adds paise and Only", () => {
    expect(rupeesInWords(1205.5)).toBe("Rupees One Thousand Two Hundred Five and Fifty Paise Only");
    expect(rupeesInWords(100)).toBe("Rupees One Hundred Only");
    expect(rupeesInWords(0.07)).toBe("Rupees Zero and Seven Paise Only");
  });
  it("rounds to paise", () => {
    expect(rupeesInWords(10.999)).toBe("Rupees Eleven Only");
  });
});
