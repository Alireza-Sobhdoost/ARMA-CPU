library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.numeric_std.all;
use work.Error_Check.all;

-- 2 MB main memory (2**20 words of 16 bits) with one even parity bit per word.
-- It needs Latency clock cycles for every access and moves whole blocks of
-- 8 words to the cache.
-- Handshake (same as Slow_Memory): the requester sets Req (with WE, Address,
-- DataIn) and keeps them unchanged until Ready = '1'. Ready stays '1' for one
-- cycle.
--   WE = '1' : write DataIn and its parity bit to Address
--   WE = '0' : read the whole block that holds Address. Word i is
--              BlockOut((i+1)*16-1 downto i*16), its stored parity ParityOut(i)
-- The memory does not check the parity: the cache does, after the transfer,
-- so errors on the way are found too.
entity Main_Memory is
	generic(AddrWidth : integer := 20;   -- 2**20 words x 2 bytes = 2 MB
	        WordBits  : integer := 3;    -- 8 words per block
	        Latency   : integer := 10);  -- cycles per access
    Port (
        clk        : in  STD_LOGIC;
        reset      : in  STD_LOGIC;
        Req        : in  STD_LOGIC;
        WE         : in  STD_LOGIC;
        Address    : in  STD_LOGIC_VECTOR(AddrWidth-1 downto 0);
        DataIn     : in  STD_LOGIC_VECTOR(15 downto 0);
        BlockOut   : out STD_LOGIC_VECTOR(2**WordBits*16-1 downto 0);
        ParityOut  : out STD_LOGIC_VECTOR(2**WordBits-1 downto 0);
        Ready      : out STD_LOGIC
    );
end Main_Memory;

architecture Behavioral of Main_Memory is
    signal Ready_i : STD_LOGIC := '0';
begin
    process (clk, reset)
        -- 17 bits per word: parity & data. A variable, not a signal: GHDL needs
        -- much less memory this way. All 0 is a valid word (parity 0)
        type mem_t is array (0 to 2**AddrWidth-1) of STD_LOGIC_VECTOR(16 downto 0);
        variable mem   : mem_t := (others => (others => '0'));
        variable count : integer range 0 to Latency := 0;
        variable base  : integer;
    begin
        if reset = '1' then
            -- memory contents are kept, only the access in progress is dropped
            count := 0;
            Ready_i <= '0';
        elsif clk'event and clk = '1' then
            if Req = '1' and Ready_i = '0' then
                if count = Latency - 1 then
                    -- the access is done now
                    count := 0;
                    if WE = '1' then
                        mem(to_integer(unsigned(Address))) := even_parity(DataIn) & DataIn;
                    else
                        -- first word of the block: Address with the word bits cleared
                        base := to_integer(unsigned(Address(AddrWidth-1 downto WordBits))) * 2**WordBits;
                        for i in 0 to 2**WordBits-1 loop
                            BlockOut((i+1)*16-1 downto i*16) <= mem(base + i)(15 downto 0);
                            ParityOut(i) <= mem(base + i)(16);
                        end loop;
                    end if;
                    Ready_i <= '1';
                else
                    count := count + 1;
                end if;
            else
                -- idle, or the cycle after Ready
                count := 0;
                Ready_i <= '0';
            end if;
        end if;
    end process;
    Ready <= Ready_i;
end Behavioral;
