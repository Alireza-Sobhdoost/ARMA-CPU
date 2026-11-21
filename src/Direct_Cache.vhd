library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.numeric_std.all;

-- Direct-mapped data cache between the CPU and Slow_Memory.
--
--   20-bit address:  [ tag : 9 bits ][ line : 6 bits ][ word : 5 bits ]
--   64 lines x 32 words; each line also stores a valid bit and its tag.
--
-- Read hit  : DataOut is ready in the same cycle, Busy = '0'
-- Read miss : Busy = '1' while the whole line is fetched from memory;
--             the next cycle it is a hit
-- Write     : write-through, no write-allocate. Memory is always written
--             (Busy = '1' until it is done); on a hit the cached word is
--             updated too, on a miss the line is not loaded
--
-- Hits / Misses count CPU accesses (reads and writes). Each access is counted
-- once, in its first cycle: a read miss is one miss, even though the cycle
-- after the refill finds the line.
entity Direct_Cache is
	generic(AddrWidth : integer := 20;
	        IndexBits : integer := 6;    -- 64 lines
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
end Direct_Cache;

architecture Behavioral of Direct_Cache is
    constant Lines   : integer := 2**IndexBits;
    constant Words   : integer := 2**WordBits;
    constant TagBits : integer := AddrWidth - IndexBits - WordBits;  -- 9

    subtype tag_t  is STD_LOGIC_VECTOR(TagBits-1 downto 0);
    subtype word_t is STD_LOGIC_VECTOR(DataWidth-1 downto 0);
    type tag_array  is array (0 to Lines-1) of tag_t;
    type line_t     is array (0 to Words-1) of word_t;
    type data_array is array (0 to Lines-1) of line_t;

    signal Valid : STD_LOGIC_VECTOR(0 to Lines-1) := (others => '0');
    signal Tags  : tag_array  := (others => (others => '0'));
    signal Data  : data_array := (others => (others => (others => '0')));

    -- The three parts of the address
    signal Tag    : tag_t;
    signal Index  : integer range 0 to Lines-1;
    signal Offset : integer range 0 to Words-1;
    signal Hit    : STD_LOGIC;
    signal ReadMiss : STD_LOGIC;

    -- Hit / miss counting
    signal Busy_i     : STD_LOGIC;
    signal InAccess   : STD_LOGIC := '0';  -- '1' = this access started in an earlier cycle
    signal NewAccess  : STD_LOGIC;         -- '1' = first cycle of an access
    signal Hit_Count  : natural := 0;
    signal Miss_Count : natural := 0;
begin
    Tag    <= Address(AddrWidth-1 downto IndexBits+WordBits);
    Index  <= to_integer(unsigned(Address(IndexBits+WordBits-1 downto WordBits)));
    Offset <= to_integer(unsigned(Address(WordBits-1 downto 0)));

    -- Hit: the line holds a valid copy of the block this address belongs to
    Hit <= '1' when Valid(Index) = '1' and Tags(Index) = Tag else '0';
    ReadMiss <= MemRead and not Hit;

    DataOut <= Data(Index)(Offset) when MemRead = '1' else (others => 'Z');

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
            Valid <= (others => '0');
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

            if Mem_Ready = '1' then
                if MemWrite = '1' then
                    if Hit = '1' then
                        -- keep the cached copy equal to memory
                        Data(Index)(Offset) <= DataIn;
                    end if;
                elsif MemRead = '1' then
                    -- refill: store the whole line and remember whose it is
                    for i in 0 to Words-1 loop
                        Data(Index)(i) <= Mem_Line((i+1)*DataWidth-1 downto i*DataWidth);
                    end loop;
                    Tags(Index)  <= Tag;
                    Valid(Index) <= '1';
                end if;
            end if;
        end if;
    end process;
end Behavioral;
