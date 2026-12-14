library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.numeric_std.all;

-- 2-way set-associative data cache between the CPU and Slow_Memory.
-- Same size and same ports as Direct_Cache (64 lines of 32 words), but the
-- lines are grouped in 32 sets of 2 ways, so two blocks whose addresses map
-- to the same set can be cached at the same time.
--
--   20-bit address:  [ tag : 10 bits ][ set : 5 bits ][ word : 5 bits ]
--   32 sets x 2 ways x 32 words; each line stores a valid bit and its tag,
--   each set stores one LRU bit (the way that was used least recently).
--
-- Read hit  : DataOut is ready in the same cycle, Busy = '0'
-- Read miss : Busy = '1' while the whole line is fetched from memory into
--             the victim way (an empty way first, else the LRU way);
--             the next cycle it is a hit
-- Write     : write-through, no write-allocate. Memory is always written
--             (Busy = '1' until it is done); on a hit the cached word is
--             updated too, on a miss no line is loaded
-- LRU       : every hit (read or write) and every refill makes that way the
--             most recently used one, so the other way becomes the victim
--
-- Hits / Misses count CPU accesses (reads and writes). Each access is counted
-- once, in its first cycle: a read miss is one miss, even though the cycle
-- after the refill finds the line.
entity TwoWay_Cache is
	generic(AddrWidth : integer := 20;
	        SetBits   : integer := 5;    -- 32 sets (x 2 ways = 64 lines)
	        WordBits  : integer := 5;    -- 32 words per line
	        DataWidth : integer := 16);
    Port (
        clk         : in  STD_LOGIC;
        reset       : in  STD_LOGIC;
        -- CPU side
        MemRead     : in  STD_LOGIC;
        MemWrite    : in  STD_LOGIC;
        Address     : in  STD_LOGIC_VECTOR(AddrWidth-1 downto 0);
        DataIn      : in  STD_LOGIC_VECTOR(DataWidth-1 downto 0);
        DataOut     : out STD_LOGIC_VECTOR(DataWidth-1 downto 0);
        Busy        : out STD_LOGIC;     -- '1' = the CPU must wait
        Hits        : out natural;       -- accesses that found their line
        Misses      : out natural;       -- accesses that did not
        -- Slow_Memory side
        Mem_Req     : out STD_LOGIC;
        Mem_WE      : out STD_LOGIC;
        Mem_Address : out STD_LOGIC_VECTOR(AddrWidth-1 downto 0);
        Mem_DataIn  : out STD_LOGIC_VECTOR(DataWidth-1 downto 0);
        Mem_Line    : in  STD_LOGIC_VECTOR(2**WordBits*DataWidth-1 downto 0);
        Mem_Ready   : in  STD_LOGIC
    );
end TwoWay_Cache;

architecture Behavioral of TwoWay_Cache is
    constant Sets    : integer := 2**SetBits;
    constant Words   : integer := 2**WordBits;
    constant TagBits : integer := AddrWidth - SetBits - WordBits;  -- 10

    subtype tag_t  is STD_LOGIC_VECTOR(TagBits-1 downto 0);
    subtype word_t is STD_LOGIC_VECTOR(DataWidth-1 downto 0);
    type line_t      is array (0 to Words-1) of word_t;
    type valid_way_t is array (0 to 1) of STD_LOGIC_VECTOR(0 to Sets-1);
    type tag_array   is array (0 to Sets-1) of tag_t;
    type tag_way_t   is array (0 to 1) of tag_array;
    type data_array  is array (0 to Sets-1) of line_t;
    type data_way_t  is array (0 to 1) of data_array;

    -- Valid(w)(s), Tags(w)(s), Data(w)(s)(word): way w of set s
    signal Valid : valid_way_t := (others => (others => '0'));
    signal Tags  : tag_way_t   := (others => (others => (others => '0')));
    signal Data  : data_way_t  := (others => (others => (others => (others => '0'))));
    signal LRU   : STD_LOGIC_VECTOR(0 to Sets-1) := (others => '0');  -- way to replace next

    -- The three parts of the address
    signal Tag    : tag_t;
    signal Set_i  : integer range 0 to Sets-1;
    signal Offset : integer range 0 to Words-1;

    signal Hit0, Hit1 : STD_LOGIC;           -- way 0 / way 1 holds the block
    signal Hit        : STD_LOGIC;
    signal HitWay     : integer range 0 to 1; -- the way that hits
    signal Victim     : integer range 0 to 1; -- the way a read miss refills
    signal ReadMiss   : STD_LOGIC;

    -- Hit / miss counting
    signal Busy_i     : STD_LOGIC;
    signal InAccess   : STD_LOGIC := '0';  -- '1' = this access started in an earlier cycle
    signal NewAccess  : STD_LOGIC;         -- '1' = first cycle of an access
    signal Hit_Count  : natural := 0;
    signal Miss_Count : natural := 0;
begin
    Tag    <= Address(AddrWidth-1 downto SetBits+WordBits);
    Set_i  <= to_integer(unsigned(Address(SetBits+WordBits-1 downto WordBits)));
    Offset <= to_integer(unsigned(Address(WordBits-1 downto 0)));

    -- Both ways of the set are compared with the tag at the same time
    Hit0 <= '1' when Valid(0)(Set_i) = '1' and Tags(0)(Set_i) = Tag else '0';
    Hit1 <= '1' when Valid(1)(Set_i) = '1' and Tags(1)(Set_i) = Tag else '0';
    Hit  <= Hit0 or Hit1;
    HitWay <= 1 when Hit1 = '1' else 0;
    ReadMiss <= MemRead and not Hit;

    -- Replacement: fill an empty way first, otherwise the least recently used
    Victim <= 0 when Valid(0)(Set_i) = '0' else
              1 when Valid(1)(Set_i) = '0' else
              to_integer(unsigned'("" & LRU(Set_i)));

    DataOut <= Data(HitWay)(Set_i)(Offset) when MemRead = '1' else (others => 'Z');

    -- Go to memory for a read miss (fetch the line) and for every write
    Mem_Req     <= ReadMiss or MemWrite;
    Mem_WE      <= MemWrite;
    Mem_Address <= Address;
    Mem_DataIn  <= DataIn;

    -- A read miss ends when the line is in the cache (the next cycle hits);
    -- a write ends in the cycle memory says Ready
    Busy_i <= ReadMiss or (MemWrite and not Mem_Ready);
    Busy   <= Busy_i;

    -- The CPU keeps asking while Busy = '1', so an access is new only if the
    -- previous cycle did not end busy
    NewAccess <= (MemRead or MemWrite) and not InAccess;
    Hits      <= Hit_Count;
    Misses    <= Miss_Count;

    process (clk, reset)
    begin
        if reset = '1' then
            Valid <= (others => (others => '0'));
            LRU <= (others => '0');
            InAccess <= '0';
            Hit_Count <= 0;
            Miss_Count <= 0;
        elsif clk'event and clk = '1' then
            -- count each access once, in its first cycle
            if NewAccess = '1' then
                if Hit = '1' then
                    Hit_Count <= Hit_Count + 1;
                else
                    Miss_Count <= Miss_Count + 1;
                end if;
            end if;
            -- still busy: the same access goes on in the next cycle
            InAccess <= Busy_i;

            -- a hit makes its way the most recently used: the other one is next
            if (MemRead = '1' or MemWrite = '1') and Hit = '1' then
                if HitWay = 0 then LRU(Set_i) <= '1'; else LRU(Set_i) <= '0'; end if;
            end if;

            if Mem_Ready = '1' then
                if MemWrite = '1' then
                    if Hit = '1' then
                        -- keep the cached copy equal to memory
                        Data(HitWay)(Set_i)(Offset) <= DataIn;
                    end if;
                elsif MemRead = '1' then
                    -- refill the victim way: whole line, tag and valid bit
                    for i in 0 to Words-1 loop
                        Data(Victim)(Set_i)(i) <= Mem_Line((i+1)*DataWidth-1 downto i*DataWidth);
                    end loop;
                    Tags(Victim)(Set_i)  <= Tag;
                    Valid(Victim)(Set_i) <= '1';
                    if Victim = 0 then LRU(Set_i) <= '1'; else LRU(Set_i) <= '0'; end if;
                end if;
            end if;
        end if;
    end process;
end Behavioral;
