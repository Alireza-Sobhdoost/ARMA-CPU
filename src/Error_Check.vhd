library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.numeric_std.all;

-- Error detection used by Main_Memory and Enhanced_Cache.
package Error_Check is
    subtype word16_t is STD_LOGIC_VECTOR(15 downto 0);

    -- Even parity bit: '0' if the word has an even number of 1s, else '1'
    function even_parity(w : STD_LOGIC_VECTOR) return STD_LOGIC;

    -- High byte + low byte, 9 bits: bit 8 is the overflow of the 8-bit sum
    function byte_sum(w : word16_t) return unsigned;

    -- 8-bit checksum of a word. The overflow is not thrown away, it is added
    -- back to the 8-bit sum (end-around carry), so 16 + 8 = 24 bits are stored
    -- and an error that only changes the overflow is still detected
    function checksum(w : word16_t) return STD_LOGIC_VECTOR;
end Error_Check;

package body Error_Check is
    function even_parity(w : STD_LOGIC_VECTOR) return STD_LOGIC is
        variable p : STD_LOGIC := '0';
    begin
        for i in w'range loop
            p := p xor w(i);
        end loop;
        return p;
    end function;

    function byte_sum(w : word16_t) return unsigned is
        variable s : unsigned(8 downto 0);
    begin
        s := unsigned('0' & w(15 downto 8)) + unsigned('0' & w(7 downto 0));
        return s;
    end function;

    function checksum(w : word16_t) return STD_LOGIC_VECTOR is
        variable s : unsigned(8 downto 0);
        variable c : unsigned(7 downto 0);
    begin
        s := byte_sum(w);
        c := s(7 downto 0);
        if s(8) = '1' then
            c := c + 1;
        end if;
        return STD_LOGIC_VECTOR(c);
    end function;
end Error_Check;
