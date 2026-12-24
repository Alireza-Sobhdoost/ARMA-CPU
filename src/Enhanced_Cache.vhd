library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.numeric_std.all;
use work.Error_Check.all;

-- 2-way set-associative cache with error detection, performance counters and
-- LRU replacement. 8 blocks of 8 words = 4 sets of 2 ways.
--
--   20-bit address:  [ tag : 15 bits ][ set : 2 bits ][ word : 3 bits ]
--   each block: valid (1) | tag (15) | 8 x [ checksum : 8 ][ data : 16 ]
--   each set  : LRU (1) = the way that was used least recently
--
-- One request at a time, handled by a state machine:
--
--   IDLE    : accept a request and register its address and data
--   LOOKUP  : compare the tag with both ways; count a hit or a miss
--   FETCH   : read the block from main memory, check the parity of its 8 words
--             and store it (with checksums) in the target way
--   CHECK   : read the word from the cache, compare its checksum
--   WR_MEM  : write the word to main memory (and to the cache on a hit)
--   ERR     : corrupt data found: Error = '1' for one cycle, then FETCH again
--   RESPOND : Busy = '0' for one cycle, DataOut is valid
--
--   read hit  : IDLE LOOKUP CHECK RESPOND
--   read miss : IDLE LOOKUP FETCH CHECK RESPOND
--   write     : IDLE LOOKUP WR_MEM RESPOND
--
-- Handshake: set MemRead or MemWrite with Address (and DataIn) and keep them
-- until Busy = '0'; the access ends at the next clock edge.
--
-- Writes are write-through without write-allocate. So main memory always has
-- the right data, and any corrupt cached block can be fetched again.
--
-- Errors: Parity guards the transfer from main memory, the checksum guards the
-- words stored in the cache. Corrupt data never reaches DataOut. If the data
-- is still corrupt after MaxRetries new fetches in one access, the cache gives
-- up: it responds with Fail = '1' and DataOut = 0.
entity Enhanced_Cache is
	generic(AddrWidth  : integer := 20;   -- 2**20 words = 2 MB
	        SetBits    : integer := 2;    -- 4 sets (x 2 ways = 8 blocks)
	        WordBits   : integer := 3;    -- 8 words per block
	        MaxRetries : integer := 3);
    Port (
        clk            : in  STD_LOGIC;
        reset          : in  STD_LOGIC;
        -- CPU side
        MemRead        : in  STD_LOGIC;
        MemWrite       : in  STD_LOGIC;
        Address        : in  STD_LOGIC_VECTOR(AddrWidth-1 downto 0);
        DataIn         : in  STD_LOGIC_VECTOR(15 downto 0);
        DataOut        : out STD_LOGIC_VECTOR(15 downto 0);  -- 0 unless a read responds
        Busy           : out STD_LOGIC;     -- '1' = the CPU must wait
        -- Error detection
        Error          : out STD_LOGIC;     -- corrupt data found, it is being fetched again
        Parity_Error   : out STD_LOGIC;     -- ... it came corrupt from main memory
        Checksum_Error : out STD_LOGIC;     -- ... it was corrupt in the cache
        Fail           : out STD_LOGIC;     -- gave up (valid when Busy = '0')
        -- Performance counters
        Hits           : out natural;       -- accesses that found their block
        Misses         : out natural;       -- accesses that did not
        Replacements   : out natural;       -- valid blocks thrown out for another one
        Errors         : out natural;       -- corrupt data found
        -- Main_Memory side
        Mem_Req        : out STD_LOGIC;
        Mem_WE         : out STD_LOGIC;
        Mem_Address    : out STD_LOGIC_VECTOR(AddrWidth-1 downto 0);
        Mem_DataIn     : out STD_LOGIC_VECTOR(15 downto 0);
        Mem_Block      : in  STD_LOGIC_VECTOR(2**WordBits*16-1 downto 0);
        Mem_Parity     : in  STD_LOGIC_VECTOR(2**WordBits-1 downto 0);
        Mem_Ready      : in  STD_LOGIC;
        -- Fault injection, only for tests: flips the bits of one stored word
        -- (checksum & data) that are '1' in Inject_Mask. Use it while idle
        Inject         : in  STD_LOGIC := '0';
        Inject_Way     : in  integer range 0 to 1 := 0;
        Inject_Address : in  STD_LOGIC_VECTOR(AddrWidth-1 downto 0) := (others => '0');
        Inject_Mask    : in  STD_LOGIC_VECTOR(23 downto 0) := (others => '0')
    );
end Enhanced_Cache;

architecture Behavioral of Enhanced_Cache is
    constant Sets    : integer := 2**SetBits;
    constant Words   : integer := 2**WordBits;
    constant TagBits : integer := AddrWidth - SetBits - WordBits;  -- 15

    subtype tag_t    is STD_LOGIC_VECTOR(TagBits-1 downto 0);
    subtype stored_t is STD_LOGIC_VECTOR(23 downto 0);             -- checksum & data
    type block_t     is array (0 to Words-1) of stored_t;
    type valid_way_t is array (0 to 1) of STD_LOGIC_VECTOR(0 to Sets-1);
    type tag_array   is array (0 to Sets-1) of tag_t;
    type tag_way_t   is array (0 to 1) of tag_array;
    type data_array  is array (0 to Sets-1) of block_t;
    type data_way_t  is array (0 to 1) of data_array;

    -- Valid(w)(s), Tags(w)(s), Data(w)(s)(word): way w of set s
    signal Valid : valid_way_t := (others => (others => '0'));
    signal Tags  : tag_way_t   := (others => (others => (others => '0')));
    signal Data  : data_way_t  := (others => (others => (others => (others => '0'))));
    signal LRU   : STD_LOGIC_VECTOR(0 to Sets-1) := (others => '0');  -- way to replace next

    type state_t is (IDLE, LOOKUP, FETCH, CHECK, WR_MEM, ERR, RESPOND);
    signal State : state_t := IDLE;

    -- The request, registered when it is accepted
    signal Req_Write   : STD_LOGIC := '0';
    signal Req_Address : STD_LOGIC_VECTOR(AddrWidth-1 downto 0) := (others => '0');
    signal Req_Data    : STD_LOGIC_VECTOR(15 downto 0) := (others => '0');
    -- The three parts of its address
    signal Tag    : tag_t;
    signal Set_i  : integer range 0 to Sets-1;
    signal Offset : integer range 0 to Words-1;

    -- Tag comparison
    signal Hit0, Hit1, Hit : STD_LOGIC;
    signal HitWay  : integer range 0 to 1;         -- the way that hits
    signal Victim  : integer range 0 to 1;         -- the way a miss refills
    signal Way     : integer range 0 to 1 := 0;    -- the way this access uses (from LOOKUP on)

    -- Error detection
    signal Parity_OK    : STD_LOGIC;                      -- all words from memory are good
    signal Stored       : stored_t;                       -- the word read from the cache
    signal New_Checksum : STD_LOGIC_VECTOR(7 downto 0);   -- computed again from its data
    signal Sum          : unsigned(8 downto 0);
    signal Sum_Overflow : STD_LOGIC;                      -- high byte + low byte > 255
    signal Checksum_OK  : STD_LOGIC;
    signal From_Memory  : STD_LOGIC := '0';               -- the error in ERR is a parity error
    signal Retries      : integer range 0 to MaxRetries := 0;
    signal Fail_i       : STD_LOGIC := '0';

    signal DataOut_i    : STD_LOGIC_VECTOR(15 downto 0) := (others => '0');
    signal Hit_Count, Miss_Count, Replace_Count, Error_Count : natural := 0;
begin
    Tag    <= Req_Address(AddrWidth-1 downto SetBits+WordBits);
    Set_i  <= to_integer(unsigned(Req_Address(SetBits+WordBits-1 downto WordBits)));
    Offset <= to_integer(unsigned(Req_Address(WordBits-1 downto 0)));

    -- Both ways of the set are compared with the tag at the same time
    Hit0 <= '1' when Valid(0)(Set_i) = '1' and Tags(0)(Set_i) = Tag else '0';
    Hit1 <= '1' when Valid(1)(Set_i) = '1' and Tags(1)(Set_i) = Tag else '0';
    Hit  <= Hit0 or Hit1;
    HitWay <= 1 when Hit1 = '1' else 0;

    -- Replacement: fill an empty way first, otherwise the least recently used
    Victim <= 0 when Valid(0)(Set_i) = '0' else
              1 when Valid(1)(Set_i) = '0' else
              1 when LRU(Set_i) = '1' else 0;

    -- Even parity of every word that comes from main memory
    process (Mem_Block, Mem_Parity)
        variable ok : STD_LOGIC;
    begin
        ok := '1';
        for i in 0 to Words-1 loop
            if even_parity(Mem_Block((i+1)*16-1 downto i*16)) /= Mem_Parity(i) then
                ok := '0';
            end if;
        end loop;
        Parity_OK <= ok;
    end process;

    -- Checksum of the word that is read from the cache
    Stored       <= Data(Way)(Set_i)(Offset);
    Sum          <= byte_sum(Stored(15 downto 0));
    Sum_Overflow <= Sum(8);
    New_Checksum <= checksum(Stored(15 downto 0));
    Checksum_OK  <= '1' when New_Checksum = Stored(23 downto 16) else '0';

    -- CPU side
    Busy    <= '1' when (MemRead = '1' or MemWrite = '1') and State /= RESPOND else '0';
    DataOut <= DataOut_i when State = RESPOND else (others => '0');
    Fail    <= Fail_i when State = RESPOND else '0';
    Error          <= '1' when State = ERR else '0';
    Parity_Error   <= From_Memory when State = ERR else '0';
    Checksum_Error <= not From_Memory when State = ERR else '0';
    Hits         <= Hit_Count;
    Misses       <= Miss_Count;
    Replacements <= Replace_Count;
    Errors       <= Error_Count;

    -- Main_Memory side
    Mem_Req     <= '1' when State = FETCH or State = WR_MEM else '0';
    Mem_WE      <= '1' when State = WR_MEM else '0';
    Mem_Address <= Req_Address;
    Mem_DataIn  <= Req_Data;

    process (clk, reset)
        -- way w of the current set was used: the other one is replaced next
        procedure use_way(w : integer) is
        begin
            if w = 0 then LRU(Set_i) <= '1'; else LRU(Set_i) <= '0'; end if;
        end procedure;
        variable inj_set, inj_word : integer;
        variable word : STD_LOGIC_VECTOR(15 downto 0);
    begin
        if reset = '1' then
            State <= IDLE;
            Valid <= (others => (others => '0'));
            LRU <= (others => '0');
            Retries <= 0;
            Fail_i <= '0';
            Hit_Count <= 0;
            Miss_Count <= 0;
            Replace_Count <= 0;
            Error_Count <= 0;
        elsif clk'event and clk = '1' then
            case State is
                when IDLE =>
                    if MemRead = '1' or MemWrite = '1' then
                        Req_Write <= MemWrite;
                        Req_Address <= Address;
                        Req_Data <= DataIn;
                        Retries <= 0;
                        Fail_i <= '0';
                        DataOut_i <= (others => '0');
                        State <= LOOKUP;
                    end if;

                when LOOKUP =>
                    -- each access passes here once, so it is counted once
                    if Hit = '1' then
                        Hit_Count <= Hit_Count + 1;
                        Way <= HitWay;
                        use_way(HitWay);
                    else
                        Miss_Count <= Miss_Count + 1;
                        Way <= Victim;
                    end if;
                    if Req_Write = '1' then
                        State <= WR_MEM;
                    elsif Hit = '1' then
                        State <= CHECK;
                    else
                        State <= FETCH;
                    end if;

                when FETCH =>
                    if Mem_Ready = '1' then
                        if Parity_OK = '1' then
                            for i in 0 to Words-1 loop
                                word := Mem_Block((i+1)*16-1 downto i*16);
                                Data(Way)(Set_i)(i) <= checksum(word) & word;
                            end loop;
                            Tags(Way)(Set_i) <= Tag;
                            Valid(Way)(Set_i) <= '1';
                            use_way(Way);
                            if Valid(Way)(Set_i) = '1' then
                                Replace_Count <= Replace_Count + 1;
                            end if;
                            State <= CHECK;
                        else
                            -- nothing is stored, the old block stays
                            From_Memory <= '1';
                            Error_Count <= Error_Count + 1;
                            State <= ERR;
                        end if;
                    end if;

                when CHECK =>
                    if Checksum_OK = '1' then
                        DataOut_i <= Stored(15 downto 0);
                        State <= RESPOND;
                    else
                        -- throw the block away; the new copy goes to the same way
                        Valid(Way)(Set_i) <= '0';
                        From_Memory <= '0';
                        Error_Count <= Error_Count + 1;
                        State <= ERR;
                    end if;

                when ERR =>
                    if Retries = MaxRetries then
                        Fail_i <= '1';
                        State <= RESPOND;
                    else
                        Retries <= Retries + 1;
                        State <= FETCH;
                    end if;

                when WR_MEM =>
                    if Mem_Ready = '1' then
                        if Hit = '1' then
                            -- keep the cached copy equal to memory
                            Data(Way)(Set_i)(Offset) <= checksum(Req_Data) & Req_Data;
                        end if;
                        State <= RESPOND;
                    end if;

                when RESPOND =>
                    State <= IDLE;
            end case;

            if Inject = '1' then
                inj_set  := to_integer(unsigned(Inject_Address(SetBits+WordBits-1 downto WordBits)));
                inj_word := to_integer(unsigned(Inject_Address(WordBits-1 downto 0)));
                Data(Inject_Way)(inj_set)(inj_word) <=
                    Data(Inject_Way)(inj_set)(inj_word) xor Inject_Mask;
            end if;
        end if;
    end process;
end Behavioral;
