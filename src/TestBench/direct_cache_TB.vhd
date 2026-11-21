library ieee;
use ieee.NUMERIC_STD.all;
use ieee.std_logic_1164.all;

-- Self-checking test of Direct_Cache + Slow_Memory on their own.
-- Every access says whether it must be a hit or a miss. The test checks the
-- data, the Hits / Misses counters, and how many cycles the cache was Busy:
--   read hit   : 0
--   read miss  : Latency + 1   (fetch the line, then hit)
--   write      : Latency       (write-through: memory is always written)
entity direct_cache_tb is
	generic(Latency : integer := 10);
end direct_cache_tb;

architecture TB_ARCHITECTURE of direct_cache_tb is
	signal clk, reset         : STD_LOGIC := '0';
	signal MemRead, MemWrite  : STD_LOGIC := '0';
	signal Address            : STD_LOGIC_VECTOR(19 downto 0) := (others => '0');
	signal DataIn, DataOut    : STD_LOGIC_VECTOR(15 downto 0) := (others => '0');
	signal Busy               : STD_LOGIC;
	signal Hits, Misses       : natural;
	signal Mem_Req, Mem_WE, Mem_Ready : STD_LOGIC;
	signal Mem_Address        : STD_LOGIC_VECTOR(19 downto 0);
	signal Mem_DataIn         : STD_LOGIC_VECTOR(15 downto 0);
	signal Mem_Line           : STD_LOGIC_VECTOR(32*16-1 downto 0);
	signal done               : boolean := false;
begin

	UUT : entity work.Direct_Cache
		port map (clk => clk, reset => reset,
			MemRead => MemRead, MemWrite => MemWrite, Address => Address,
			DataIn => DataIn, DataOut => DataOut, Busy => Busy,
			Hits => Hits, Misses => Misses,
			Mem_Req => Mem_Req, Mem_WE => Mem_WE, Mem_Address => Mem_Address,
			Mem_DataIn => Mem_DataIn, Mem_Line => Mem_Line, Mem_Ready => Mem_Ready);

	MEM : entity work.Slow_Memory
		generic map (Latency => Latency)
		port map (clk => clk, reset => reset,
			Req => Mem_Req, WE => Mem_WE, Address => Mem_Address,
			DataIn => Mem_DataIn, LineOut => Mem_Line, Ready => Mem_Ready);

	clk <= not clk after 4 ns when not done;

	process
		variable errors : integer := 0;

		procedure check(ok : boolean; msg : string) is
		begin
			if not ok then
				errors := errors + 1;
				report msg severity error;
			end if;
		end procedure;

		-- Hold the request until Busy = '0' (like the CPU does), count the
		-- busy cycles, then finish the access at the next clock edge
		procedure access_mem(name : string; write : boolean; addr : integer;
		                     value : std_logic_vector(15 downto 0); expect_hit : boolean) is
			variable busy_cycles   : integer := 0;
			variable busy_expected : integer;
			variable hits_before   : natural := Hits;
			variable misses_before : natural := Misses;
		begin
			if write then
				busy_expected := Latency;
			elsif expect_hit then
				busy_expected := 0;
			else
				busy_expected := Latency + 1;
			end if;

			Address <= std_logic_vector(to_unsigned(addr, 20));
			if write then
				MemWrite <= '1';
				DataIn <= value;
			else
				MemRead <= '1';
			end if;
			wait for 1 ns;
			-- (a broken cache could stay busy forever, so give up after 100 cycles)
			while Busy = '1' and busy_cycles < 100 loop
				wait until clk = '1';
				wait for 1 ns;
				busy_cycles := busy_cycles + 1;
			end loop;
			if not write then
				check(DataOut = value, name & ": read " & integer'image(to_integer(unsigned(DataOut))) &
					", expected " & integer'image(to_integer(unsigned(value))));
			end if;
			check(busy_cycles = busy_expected, name & ": busy for " & integer'image(busy_cycles) &
				" cycles, expected " & integer'image(busy_expected));
			wait until clk = '1';     -- the access completes at this edge
			wait for 1 ns;
			MemRead <= '0';
			MemWrite <= '0';

			-- exactly one counter went up by one
			if expect_hit then
				check(Hits = hits_before + 1 and Misses = misses_before,
					name & ": expected a hit, counters went from " & integer'image(hits_before) & "/" &
					integer'image(misses_before) & " to " & integer'image(Hits) & "/" & integer'image(Misses));
			else
				check(Misses = misses_before + 1 and Hits = hits_before,
					name & ": expected a miss, counters went from " & integer'image(hits_before) & "/" &
					integer'image(misses_before) & " to " & integer'image(Hits) & "/" & integer'image(Misses));
			end if;
		end procedure;

		constant HIT  : boolean := true;
		constant MISS : boolean := false;
		-- 2053 = 0x00805: line 0 like address 5, but tag 1 instead of tag 0
		constant SAME_LINE_AS_5 : integer := 2053;
	begin
		reset <= '1';
		wait for 2 ns;
		reset <= '0';
		wait until clk = '1';
		wait for 1 ns;

		access_mem("first read (cold miss)",       false, 5,  x"0000", MISS);
		access_mem("same line, other word",        false, 6,  x"0000", HIT);
		access_mem("write hit",                    true,  5,  x"1111", HIT);
		access_mem("read after write hit",         false, 5,  x"1111", HIT);
		access_mem("write miss (no allocate)",     true,  SAME_LINE_AS_5, x"2222", MISS);
		access_mem("line still holds tag 0",       false, 5,  x"1111", HIT);
		access_mem("other tag, same line",         false, SAME_LINE_AS_5, x"2222", MISS);
		access_mem("back to tag 0 (conflict)",     false, 5,  x"1111", MISS);
		access_mem("last word of line 0",          false, 31, x"0000", HIT);
		access_mem("first word of line 1",         false, 32, x"0000", MISS);
		access_mem("write hit in line 1",          true,  40, x"3333", HIT);
		access_mem("read it back",                 false, 40, x"3333", HIT);
		access_mem("line 0 still cached",          false, 5,  x"1111", HIT);
		access_mem("top of 20-bit memory, write",  true,  2**20 - 1, x"ABCD", MISS);
		access_mem("top of 20-bit memory, read",   false, 2**20 - 1, x"ABCD", MISS);
		check(Hits = 8 and Misses = 7, "totals before reset: " & integer'image(Hits) & " hits, " &
			integer'image(Misses) & " misses, expected 8 and 7");

		-- reset empties the cache and the counters, but memory keeps its contents
		reset <= '1';
		wait for 2 ns;
		reset <= '0';
		check(Hits = 0 and Misses = 0, "counters not cleared by reset");
		access_mem("after reset",                  false, 5,  x"1111", MISS);
		access_mem("after reset, line 1",          false, 40, x"3333", MISS);

		assert errors = 0 report "FAIL: Direct_Cache test, " & integer'image(errors) & " errors" severity failure;
		report "PASS: Direct_Cache test";
		done <= true;
		wait;
	end process;

end TB_ARCHITECTURE;
