library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.numeric_std.all;

-- Main memory that needs Latency clock cycles for every access.
-- Handshake: the requester sets Req (with WE, Address, DataIn) and keeps them
-- unchanged until Ready = '1'. Ready stays '1' for one cycle.
--   WE = '1' : write DataIn to Address
--   WE = '0' : read the whole line (2**WordBits words) that holds Address
-- Word i of the line is LineOut((i+1)*DataWidth-1 downto i*DataWidth).
entity Slow_Memory is
	generic(AddrWidth : integer := 20;   -- 2**20 words
	        WordBits  : integer := 5;    -- 32 words per line
	        DataWidth : integer := 16;
	        Latency   : integer := 10);  -- cycles per access
    Port (
        clk        : in  STD_LOGIC;
        reset      : in  STD_LOGIC;
        Req        : in  STD_LOGIC;
        WE         : in  STD_LOGIC;
        Address    : in  STD_LOGIC_VECTOR(AddrWidth-1 downto 0);
        DataIn     : in  STD_LOGIC_VECTOR(DataWidth-1 downto 0);
        LineOut    : out STD_LOGIC_VECTOR(2**WordBits*DataWidth-1 downto 0);
        Ready      : out STD_LOGIC
    );
end Slow_Memory;

architecture Behavioral of Slow_Memory is
signal Ready_i : STD_LOGIC := '0';
begin
    process (clk, reset)
        -- A variable, not a signal: GHDL needs ~40 MB for 2**20 words this way
        Type MyMem is array(0 to 2**AddrWidth - 1) of std_logic_vector(DataWidth -1 downto 0);
        variable mem   : MyMem := (others => (others => '0'));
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
                        mem(to_integer(unsigned(Address))) := DataIn;
                    else
                        -- first word of the line: Address with the word bits cleared
                        base := to_integer(unsigned(Address(AddrWidth-1 downto WordBits))) * 2**WordBits;
                        for i in 0 to 2**WordBits - 1 loop
                            LineOut((i+1)*DataWidth-1 downto i*DataWidth) <= mem(base + i);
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
