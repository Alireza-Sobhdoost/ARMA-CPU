library ieee;
use ieee.NUMERIC_STD.all;
use ieee.std_logic_1164.all;

-- Self-checking test of TwoWay_Cache + Slow_Memory on their own.
-- Every access says whether it must be a hit or a miss. The test checks the
-- data, the Hits / Misses counters, and how many cycles the cache was Busy:
--   read hit   : 0
--   read miss  : Latency + 1   (fetch the line, then hit)
--   write      : Latency       (write-through: memory is always written)
--
-- Address = [ tag : 10 ][ set : 5 ][ word : 5 ]. Addresses 5, 1029, 2053 and
-- 3077 all map to set 0 (word 5) with tags 0, 1, 2 and 3. Two of them fit in
-- the set at once; a third one replaces the least recently used.
entity twoway_cache_tb is
	generic(Latency : integer := 10);
end twoway_cache_tb;

architecture TB_ARCHITECTURE of twoway_cache_tb is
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
	-- number of the access in progress, to find it in the waveform
	signal Step               : natural := 0;
begin

	UUT : entity work.TwoWay_Cache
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
		variable n_hits, n_misses : natural := 0;   -- expected totals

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
			if expect_hit then n_hits := n_hits + 1; else n_misses := n_misses + 1; end if;

			Step <= Step + 1;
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
		-- set 0, word 5, with tags 0..3
		constant A0 : integer := 5;
		constant A1 : integer := 5 + 1*1024;   -- 1029
		constant A2 : integer := 5 + 2*1024;   -- 2053
		constant A3 : integer := 5 + 3*1024;   -- 3077
	begin
		reset <= '1';
		wait for 2 ns;
		reset <= '0';
		wait until clk = '1';
		wait for 1 ns;

		-- basics (like the direct-mapped cache)
		access_mem("first read (cold miss)",        false, A0, x"0000", MISS);  -- set 0: way 0 <- tag 0
		access_mem("same line, other word",         false, 6,  x"0000", HIT);
		access_mem("write hit",                     true,  A0, x"1111", HIT);
		access_mem("read after write hit",          false, A0, x"1111", HIT);
		access_mem("write miss (no allocate)",      true,  A1, x"2222", MISS);
		access_mem("set still holds only tag 0",    false, A0, x"1111", HIT);

		-- two tags in one set: no conflict miss (a direct-mapped cache misses here)
		access_mem("tag 1, same set -> way 1",      false, A1, x"2222", MISS);  -- empty way 1 is used
		access_mem("tag 0 still cached",            false, A0, x"1111", HIT);   -- LRU = way 1
		access_mem("tag 1 still cached",            false, A1, x"2222", HIT);   -- LRU = way 0
		access_mem("tag 0 again",                   false, A0, x"1111", HIT);   -- LRU = way 1 (tag 1)

		-- third tag: replaces the least recently used way
		access_mem("write miss tag 2",              true,  A2, x"3333", MISS);
		access_mem("tag 2 replaces LRU tag 1",      false, A2, x"3333", MISS);  -- way 1 <- tag 2, LRU = way 0
		access_mem("tag 0 kept (was MRU)",          false, A0, x"1111", HIT);   -- LRU = way 1 (tag 2)
		access_mem("tag 1 was evicted",             false, A1, x"2222", MISS);  -- way 1 <- tag 1, LRU = way 0
		access_mem("tag 2 was evicted",             false, A2, x"3333", MISS);  -- way 0 <- tag 2, LRU = way 1
		access_mem("tag 0 was evicted",             false, A0, x"1111", MISS);  -- way 1 <- tag 0, LRU = way 0
		access_mem("tag 1 was evicted",             false, A1, x"2222", MISS);  -- way 0 <- tag 1, LRU = way 1

		-- write hits update the right way
		access_mem("write hit, way 0 (tag 1)",      true,  A1, x"4444", HIT);   -- LRU = way 1
		access_mem("write hit, way 1 (tag 0)",      true,  A0, x"5555", HIT);   -- LRU = way 0
		access_mem("read way 0 (tag 1)",            false, A1, x"4444", HIT);
		access_mem("read way 1 (tag 0)",            false, A0, x"5555", HIT);
		access_mem("last word of tag-0 line",       false, 31, x"0000", HIT);

		-- another set is independent of set 0
		access_mem("first word of set 1",           false, 32, x"0000", MISS);
		access_mem("write hit in set 1",            true,  40, x"6666", HIT);
		access_mem("read it back",                  false, 40, x"6666", HIT);
		access_mem("set 1, tag 1 -> way 1",         false, 40 + 1024, x"0000", MISS);
		access_mem("set 1, tag 0 still cached",     false, 40, x"6666", HIT);
		access_mem("set 0 untouched (tag 1)",       false, A1, x"4444", HIT);
		access_mem("set 0 untouched (tag 0)",       false, A0, x"5555", HIT);
		access_mem("tag 3, set 0: replaces tag 1",  false, A3, x"0000", MISS);  -- LRU was way 0 (tag 1)
		access_mem("tag 0 kept",                    false, A0, x"5555", HIT);
		access_mem("tag 1 evicted",                 false, A1, x"4444", MISS);

		-- edges of the 20-bit memory
		access_mem("top of 20-bit memory, write",   true,  2**20 - 1, x"ABCD", MISS);
		access_mem("top of 20-bit memory, read",    false, 2**20 - 1, x"ABCD", MISS);

		check(Hits = n_hits and Misses = n_misses, "totals before reset: " & integer'image(Hits) &
			" hits, " & integer'image(Misses) & " misses, expected " & integer'image(n_hits) &
			" and " & integer'image(n_misses));
		report "Before reset: " & integer'image(Hits) & " hits, " & integer'image(Misses) & " misses";

		-- reset empties the cache and the counters, but memory keeps its contents
		reset <= '1';
		wait for 2 ns;
		reset <= '0';
		check(Hits = 0 and Misses = 0, "counters not cleared by reset");
		access_mem("after reset",                   false, A0, x"5555", MISS);
		access_mem("after reset, same set tag 1",   false, A1, x"4444", MISS);
		access_mem("after reset, both cached",      false, A0, x"5555", HIT);

		assert errors = 0 report "FAIL: TwoWay_Cache test, " & integer'image(errors) & " errors" severity failure;
		report "PASS: TwoWay_Cache test";
		done <= true;
		wait;
	end process;

end TB_ARCHITECTURE;
