library IEEE;
use IEEE.STD_LOGIC_1164.ALL;    
use IEEE.numeric_std.all; 
entity Memory_Unit is  
	generic(AddrWidth : integer:=4;
	DataWidth : integer := 16);
    Port (
        clk        : in  STD_LOGIC;
        MemRead    : in  STD_LOGIC;
        MemWrite   : in  STD_LOGIC;
        Address    : in  STD_LOGIC_VECTOR(AddrWidth-1 downto 0);
        DataIn     : in  STD_LOGIC_VECTOR(DataWidth-1 downto 0);
        DataOut    : out  STD_LOGIC_VECTOR(DataWidth-1 downto 0)
    );
end Memory_Unit;

architecture Behavioral of Memory_Unit is
begin
    -- The memory is a variable, not a signal: for large memories GHDL needs
    -- far less RAM that way (a 64K-word signal takes about 400 MB)
    process (clk, MemRead, Address)
        Type MyMem is array((2 ** AddrWidth) -1 downto 0) of std_logic_vector(DataWidth -1 downto 0);
        variable mem : MyMem := (others => (others => '0'));
    begin
        if clk'event and clk = '1' then
            if MemWrite = '1' then
                mem(to_integer(unsigned(Address))) := DataIn;
            end if;
        end if;
        if MemRead = '1' then
            DataOut <= mem(to_integer(unsigned(Address)));
        else
            DataOut <= (others => 'Z');
        end if;
    end process;
end Behavioral;
