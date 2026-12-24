library ieee;
use ieee.NUMERIC_STD.all;
use ieee.std_logic_1164.all;
use ieee.math_real.all;
use work.Error_Check.all;

-- Self-checking test of Enhanced_Cache + Main_Memory.
--   1. the parity and checksum functions, for all 65536 words
--   2. directed tests: hit, miss, LRU, writes, parity error, checksum error, ...
--   3. RandomTests random accesses with random faults, compared with a model
--      of the cache kept in this testbench
-- Every access checks the data, all four counters, the number of Error pulses
-- and the number of busy cycles. (L = memory latency)
--   read hit : 3      read miss : L + 4      write : L + 3
--   each parity error adds L + 2, a checksum error L + 3
--
-- Address = [ tag : 15 ][ set : 2 ][ word : 3 ], so addresses that differ by a
-- multiple of 32 map to the same set.
-- Faults: Bus_Mask flips bits between memory and cache, the Inject port flips
-- bits stored in the cache.
entity enhanced_cache_tb is
	generic(Latency     : integer := 10;
	        RandomTests : integer := 3000);
end enhanced_cache_tb;

architecture TB_ARCHITECTURE of enhanced_cache_tb is
	constant MaxRetries : integer := 3;

	signal clk, reset         : STD_LOGIC := '0';
	signal MemRead, MemWrite  : STD_LOGIC := '0';
	signal Address            : STD_LOGIC_VECTOR(19 downto 0) := (others => '0');
	signal DataIn, DataOut    : STD_LOGIC_VECTOR(15 downto 0) := (others => '0');
	signal Busy, Error, Parity_Error, Checksum_Error, Fail : STD_LOGIC;
	signal Hits, Misses, Replacements, Errors : natural;
	signal Mem_Req, Mem_WE, Mem_Ready : STD_LOGIC;
	signal Mem_Address        : STD_LOGIC_VECTOR(19 downto 0);
	signal Mem_DataIn         : STD_LOGIC_VECTOR(15 downto 0);
	signal Inject             : STD_LOGIC := '0';
	signal Inject_Way         : integer range 0 to 1 := 0;
	signal Inject_Address     : STD_LOGIC_VECTOR(19 downto 0) := (others => '0');
	signal Inject_Mask        : STD_LOGIC_VECTOR(23 downto 0) := (others => '0');

	-- The bus between memory and cache: parity (8) & block (128). The block
	-- reads number Transfers < Bad_Until arrive with the Bus_Mask bits flipped
	signal Bus_Clean, Bus_Data, Bus_Mask : STD_LOGIC_VECTOR(135 downto 0) := (others => '0');
	signal Transfers          : natural := 0;
	signal Bad_Until          : natural := 0;

	signal Parity_Pulses, Checksum_Pulses : natural := 0;
	signal done               : boolean := false;
	-- what is being tested, to find it in the waveform
	type phase_t is (START, READ_MISS, READ_HIT, WRITE_HIT, WRITE_MISS, LRU_TEST,
	                 PARITY_TEST, CHECKSUM_TEST, OVERFLOW_TEST, FAIL_TEST, MEMORY_END, RESET_TEST, RANDOM_TEST);
	signal Phase              : phase_t := START;
begin

	UUT : entity work.Enhanced_Cache
		generic map (MaxRetries => MaxRetries)
		port map (clk => clk, reset => reset,
			MemRead => MemRead, MemWrite => MemWrite, Address => Address,
			DataIn => DataIn, DataOut => DataOut, Busy => Busy,
			Error => Error, Parity_Error => Parity_Error,
			Checksum_Error => Checksum_Error, Fail => Fail,
			Hits => Hits, Misses => Misses, Replacements => Replacements, Errors => Errors,
			Mem_Req => Mem_Req, Mem_WE => Mem_WE, Mem_Address => Mem_Address,
			Mem_DataIn => Mem_DataIn, Mem_Block => Bus_Data(127 downto 0),
			Mem_Parity => Bus_Data(135 downto 128), Mem_Ready => Mem_Ready,
			Inject => Inject, Inject_Way => Inject_Way,
			Inject_Address => Inject_Address, Inject_Mask => Inject_Mask);

	MEM : entity work.Main_Memory
		generic map (Latency => Latency)
		port map (clk => clk, reset => reset,
			Req => Mem_Req, WE => Mem_WE, Address => Mem_Address, DataIn => Mem_DataIn,
			BlockOut => Bus_Clean(127 downto 0), ParityOut => Bus_Clean(135 downto 128),
			Ready => Mem_Ready);

	Bus_Data <= Bus_Clean xor Bus_Mask when Transfers < Bad_Until else Bus_Clean;

	clk <= not clk after 4 ns when not done;

	-- Watches the outputs in every cycle
	process (clk)
	begin
		if clk'event and clk = '1' then
			if Mem_Ready = '1' and Mem_WE = '0' then
				Transfers <= Transfers + 1;
			end if;
			if Parity_Error = '1' then Parity_Pulses <= Parity_Pulses + 1; end if;
			if Checksum_Error = '1' then Checksum_Pulses <= Checksum_Pulses + 1; end if;
			assert Error = (Parity_Error or Checksum_Error)
				report "Error is not Parity_Error or Checksum_Error" severity failure;
			-- nothing on DataOut before the data was checked
			assert Busy = '0' or DataOut = x"0000"
				report "DataOut is not 0 while the cache is busy" severity failure;
		end if;
	end process;

	process
		variable bad : integer := 0;    -- failed checks

		-- Model of the cache: which block is in each way, and what main memory
		-- must contain
		type way_pair is array (0 to 1) of integer;
		type model_t  is array (0 to 3) of way_pair;
		type words_t  is array (0 to 2**20-1) of integer;
		variable m_block : model_t := (others => (others => -1));   -- address / 8, -1 = empty
		variable m_old   : way_pair;
		type lru_t is array (0 to 3) of integer;
		variable m_lru   : lru_t := (others => 0);
		variable m_mem   : words_t := (others => 0);
		variable n_hits, n_misses, n_repl, n_errors : natural := 0;

		variable seed1 : positive := 14;
		variable seed2 : positive := 5;
		impure function rnd(n : integer) return integer is   -- 0 .. n-1
			variable r : real;
		begin
			uniform(seed1, seed2, r);
			return integer(floor(r * real(n)));
		end function;

		procedure check(ok : boolean; msg : string) is
		begin
			if not ok then
				bad := bad + 1;
				if bad <= 20 then
					-- (the signal Error hides the severity level error)
					report msg severity std.standard.error;
				end if;
			end if;
		end procedure;

		function img(n : integer) return string is
		begin
			return integer'image(n);
		end function;

		-- flip bits of the word stored for addr in the given way
		procedure corrupt(w : integer; addr : integer; mask : std_logic_vector(23 downto 0)) is
		begin
			Inject_Way <= w;
			Inject_Address <= std_logic_vector(to_unsigned(addr, 20));
			Inject_Mask <= mask;
			Inject <= '1';
			wait until clk = '1';
			wait for 1 ns;
			Inject <= '0';
		end procedure;

		-- One access. bus_errors: how many transfers arrive corrupt (word 'addr'
		-- of the block, bit bus_bit; 16 = parity bit). word_bad: the word was
		-- corrupted in the cache before. The model says hit or miss; directed
		-- tests also give the expected result: 'h', 'm' or '-' (do not care)
		procedure go(name : string; write : boolean; addr : integer; value : integer := 0;
		             expect : character := '-'; bus_errors : integer := 0;
		             bus_bit : integer := 0; word_bad : boolean := false) is
			constant s : integer := (addr / 8) mod 4;
			constant b : integer := addr / 8;
			variable w, cycles, exp_cycles, exp_parity, exp_checksum : integer := 0;
			variable p0, c0 : natural;
			variable is_hit, gave_up : boolean;
			variable mask : std_logic_vector(135 downto 0) := (others => '0');
		begin
			---- expected result, from the model
			is_hit := m_block(s)(0) = b or m_block(s)(1) = b;
			if is_hit then
				n_hits := n_hits + 1;
				if m_block(s)(1) = b then w := 1; else w := 0; end if;
			else
				n_misses := n_misses + 1;
				if m_block(s)(0) = -1 then w := 0;
				elsif m_block(s)(1) = -1 then w := 1;
				else w := m_lru(s); end if;
			end if;
			check(expect = '-' or (expect = 'h') = is_hit, name & ": the test expects another hit/miss");
			gave_up := false;
			if write then
				exp_cycles := Latency + 3;
				if is_hit then m_lru(s) := 1 - w; end if;
				m_mem(addr) := value;
			else
				exp_cycles := 3;
				if is_hit and word_bad then
					exp_checksum := 1;
					exp_cycles := 3 + 2;       -- ERR, and CHECK again
					m_block(s)(w) := -1;       -- the corrupt block is thrown away
				end if;
				if not is_hit or word_bad then
					exp_parity := bus_errors;
					-- a checksum error already used one of the retries
					if bus_errors > MaxRetries - exp_checksum then
						gave_up := true;
						exp_parity := MaxRetries + 1 - exp_checksum;
						exp_cycles := exp_cycles - 1 + exp_parity * (Latency + 2);  -- no last CHECK
					else
						exp_cycles := exp_cycles + Latency + 1 + exp_parity * (Latency + 2);
						if m_block(s)(w) /= -1 then n_repl := n_repl + 1; end if;
						m_block(s)(w) := b;
					end if;
				end if;
				if is_hit or not gave_up then m_lru(s) := 1 - w; end if;
			end if;
			n_errors := n_errors + exp_parity + exp_checksum;

			---- do it
			p0 := Parity_Pulses;
			c0 := Checksum_Pulses;
			if bus_bit = 16 then mask(128 + addr mod 8) := '1';
			else mask((addr mod 8) * 16 + bus_bit) := '1'; end if;
			Bus_Mask <= mask;
			Bad_Until <= Transfers + bus_errors;
			Address <= std_logic_vector(to_unsigned(addr, 20));
			if write then
				MemWrite <= '1';
				DataIn <= std_logic_vector(to_unsigned(value, 16));
			else
				MemRead <= '1';
			end if;
			wait for 1 ns;
			while Busy = '1' and cycles < 500 loop
				wait until clk = '1';
				wait for 1 ns;
				cycles := cycles + 1;
				-- the address is registered: changing the inputs must not matter
				if cycles = 1 then
					Address <= (others => '1');
					DataIn <= (others => '1');
				end if;
			end loop;

			---- compare
			check(cycles = exp_cycles, name & ": busy for " & img(cycles) & " cycles, expected " & img(exp_cycles));
			check((Fail = '1') = gave_up, name & ": wrong Fail");
			if not write then
				if gave_up then
					check(DataOut = x"0000", name & ": Fail, but DataOut is not 0");
				else
					check(to_integer(unsigned(DataOut)) = m_mem(addr), name & ": read " &
						img(to_integer(unsigned(DataOut))) & ", expected " & img(m_mem(addr)));
				end if;
			end if;
			check(Hits = n_hits and Misses = n_misses, name & ": " & img(Hits) & " hits " & img(Misses) &
				" misses, expected " & img(n_hits) & " and " & img(n_misses));
			check(Replacements = n_repl, name & ": " & img(Replacements) & " replacements, expected " & img(n_repl));
			check(Errors = n_errors, name & ": " & img(Errors) & " errors, expected " & img(n_errors));
			check(Parity_Pulses - p0 = exp_parity, name & ": wrong number of Parity_Error pulses");
			check(Checksum_Pulses - c0 = exp_checksum, name & ": wrong number of Checksum_Error pulses");
			wait until clk = '1';     -- the access completes at this edge
			wait for 1 ns;
			MemRead <= '0';
			MemWrite <= '0';
			Bad_Until <= 0;
		end procedure;

		procedure do_reset is
		begin
			reset <= '1';
			wait for 2 ns;
			reset <= '0';
			m_block := (others => (others => -1));
			m_lru := (others => 0);
			n_hits := 0; n_misses := 0; n_repl := 0; n_errors := 0;
			wait until clk = '1';
			wait for 1 ns;
		end procedure;

		variable w16, x16 : std_logic_vector(15 downto 0);
		variable ones, addr, s, w, bus_err : integer;
		variable mask24 : std_logic_vector(23 downto 0);
		variable hit_way : integer;
	begin
		---------------------------------------------------- 1. check functions
		for i in 0 to 65535 loop
			w16 := std_logic_vector(to_unsigned(i, 16));
			ones := 0;
			for k in 0 to 15 loop
				if w16(k) = '1' then ones := ones + 1; end if;
			end loop;
			check((even_parity(w16) = '1') = (ones mod 2 = 1), "even_parity is wrong for " & img(i));
			-- checksum: the byte sum, with the overflow added back
			s := i / 256 + i mod 256;
			check(to_integer(byte_sum(w16)) = s, "byte_sum is wrong for " & img(i));
			check(to_integer(unsigned(checksum(w16))) = s mod 256 + s / 256, "checksum is wrong for " & img(i));
			-- every single-bit error in the data changes it
			for k in 0 to 15 loop
				x16 := w16;
				x16(k) := not x16(k);
				check(checksum(x16) /= checksum(w16), "a flipped bit is not detected in " & img(i));
			end loop;
		end loop;

		---------------------------------------------------- 2. directed tests
		do_reset;
		Phase <= WRITE_MISS;    -- writes go to memory only: no block is loaded
		go("write miss A",              true,  5,       16#1111#, 'm');
		go("write miss B",              true,  5 + 32,  16#2222#, 'm');
		go("write miss C",              true,  5 + 64,  16#3333#, 'm');
		Phase <= READ_MISS;
		go("cold miss A -> way 0",      false, 5,       expect => 'm');
		Phase <= READ_HIT;
		go("read hit A",                false, 5,       expect => 'h');
		go("same block, other word",    false, 7,       expect => 'h');
		Phase <= WRITE_HIT;
		go("write hit A",               true,  6,       16#ABCD#, 'h');
		go("read it back",              false, 6,       expect => 'h');

		Phase <= LRU_TEST;      -- A, B and C map to set 0, which has 2 ways
		go("miss B -> empty way 1",     false, 5 + 32,  expect => 'm');
		go("hit A, B becomes LRU",      false, 5,       expect => 'h');
		go("miss C replaces B",         false, 5 + 64,  expect => 'm');
		go("A is still cached",         false, 5,       expect => 'h');
		go("B was replaced, C goes",    false, 5 + 32,  expect => 'm');
		go("write hit A, B is LRU",     true,  5,       16#4444#, 'h');
		go("C replaces B",              false, 5 + 64,  expect => 'm');
		go("A is still cached",         false, 5,       16#4444#, 'h');

		Phase <= PARITY_TEST;   -- set 1
		go("write",                     true,  10,      16#00FF#, 'm');
		go("bit error on the bus",      false, 10,      expect => 'm', bus_errors => 1, bus_bit => 3);
		go("now a clean hit",           false, 10,      expect => 'h');
		go("parity bit flipped, twice", false, 10 + 32, expect => 'm', bus_errors => 2, bus_bit => 16);

		Phase <= CHECKSUM_TEST;
		corrupt(0, 10, x"000010");
		go("data bit flipped in cache", false, 10,      expect => 'h', word_bad => true);
		go("now a clean hit",           false, 10,      expect => 'h');
		corrupt(0, 10, x"010000");
		go("checksum bit flipped",      false, 10,      expect => 'h', word_bad => true);
		corrupt(0, 10, x"000003");      -- two bits: even parity would not see it
		go("two bits flipped",          false, 10,      expect => 'h', word_bad => true);
		corrupt(0, 10, x"000010");
		go("a write repairs the word",  true,  10,      16#0F0F#, 'h');
		go("clean after the write",     false, 10,      expect => 'h');

		Phase <= OVERFLOW_TEST; -- set 2
		go("write F0A5",                true,  16,      16#F0A5#, 'm');
		go("F0 + A5 = 195h: overflow",  false, 16,      expect => 'm');
		-- F0A5 -> 7025: 70 + 25 = 95h, the same low 8 bits, only the overflow differs
		corrupt(0, 16, x"008080");
		go("only the overflow differs", false, 16,      expect => 'h', word_bad => true);

		Phase <= FAIL_TEST;     -- set 3
		go("write",                     true,  26,      16#5A5A#, 'm');
		go("always corrupt: give up",   false, 26,      expect => 'm', bus_errors => 99);
		go("memory works again",        false, 26,      expect => 'm');
		corrupt(0, 26, x"000001");
		go("corrupt in cache and bus",  false, 26,      expect => 'h', bus_errors => 99, word_bad => true);
		go("memory works again",        false, 26,      expect => 'm');

		Phase <= MEMORY_END;    -- last word of the 2 MB memory
		go("write last word",           true,  2**20-1, 16#BEEF#, 'm');
		go("read last word",            false, 2**20-1, expect => 'm');

		report "Directed tests: " & img(Hits) & " hits, " & img(Misses) & " misses, " &
			img(Replacements) & " replacements, " & img(Errors) & " errors detected";

		Phase <= RESET_TEST;    -- empties the cache, memory keeps its contents
		do_reset;
		check(Hits = 0 and Misses = 0 and Replacements = 0 and Errors = 0, "counters not cleared by reset");
		go("after reset",               false, 5,       expect => 'm');

		---------------------------------------------------- 3. random tests
		Phase <= RANDOM_TEST;
		for i in 1 to RandomTests loop
			addr := rnd(128);                      -- 4 blocks for each set
			if rnd(4) = 0 then
				go("random write", true, addr, rnd(65536));
			else
				-- sometimes corrupt the word first, if it is cached
				s := (addr / 8) mod 4;
				hit_way := -1;
				for k in 0 to 1 loop
					if m_block(s)(k) = addr / 8 then hit_way := k; end if;
				end loop;
				bus_err := 0;
				if rnd(8) = 0 then bus_err := 1 + rnd(5); end if;
				if hit_way >= 0 and rnd(4) = 0 then
					mask24 := (others => '0');
					mask24(rnd(24)) := '1';
					corrupt(hit_way, addr, mask24);
					go("random read, corrupt word", false, addr, bus_errors => bus_err,
						bus_bit => rnd(17), word_bad => true);
				else
					go("random read", false, addr, bus_errors => bus_err, bus_bit => rnd(17));
				end if;
			end if;
		end loop;
		report "Random tests: " & img(Hits) & " hits, " & img(Misses) & " misses, " &
			img(Replacements) & " replacements, " & img(Errors) & " errors detected";

		assert bad = 0 report "FAIL: Enhanced_Cache test, " & img(bad) & " errors" severity failure;
		report "PASS: Enhanced_Cache test";
		done <= true;
		wait;
	end process;

end TB_ARCHITECTURE;
