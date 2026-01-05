// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/* ================= ERC20 BASE INTERFACES ================= */
interface IERC20 {
    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 value) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
}

interface IERC20Metadata is IERC20 {
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function decimals() external view returns (uint8);
}

/* ================= CONTEXT ================= */
abstract contract Context {
    function _msgSender() internal view virtual returns (address) { return msg.sender; }
    function _msgData() internal view virtual returns (bytes calldata) { return msg.data; }
}

/* ================= OWNABLE ================= */
abstract contract Ownable is Context {
    address public owner;
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    constructor(address _owner) {
        owner = _owner;
        emit OwnershipTransferred(address(0), _owner);
    }

    modifier onlyOwner() {
        require(_msgSender() == owner, "Ownable: caller is not the owner");
        _;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), "Ownable: new owner is zero address");
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }
}

/* ================= ERC20 IMPLEMENTATION ================= */
abstract contract ERC20 is Context, IERC20, IERC20Metadata {
    mapping(address => uint256) private _balances;
    mapping(address => mapping(address => uint256)) private _allowances;
    uint256 private _totalSupply;
    string private _name;
    string private _symbol;

    constructor(string memory name_, string memory symbol_) {
        _name = name_;
        _symbol = symbol_;
    }

    function name() public view virtual override returns (string memory) { return _name; }
    function symbol() public view virtual override returns (string memory) { return _symbol; }
    function decimals() public view virtual override returns (uint8) { return 6; }
    function totalSupply() public view virtual override returns (uint256) { return _totalSupply; }
    function balanceOf(address account) public view virtual override returns (uint256) { return _balances[account]; }

    function transfer(address to, uint256 value) public virtual override returns (bool) {
        _transfer(_msgSender(), to, value);
        return true;
    }

    function allowance(address owner, address spender) public view virtual override returns (uint256) {
        return _allowances[owner][spender];
    }

    function approve(address spender, uint256 value) public virtual override returns (bool) {
        _approve(_msgSender(), spender, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) public virtual override returns (bool) {
        _spendAllowance(from, _msgSender(), value);
        _transfer(from, to, value);
        return true;
    }

    function _transfer(address from, address to, uint256 value) internal virtual {
        require(from != address(0), "ERC20: transfer from zero");
        require(to != address(0), "ERC20: transfer to zero");
        uint256 fromBalance = _balances[from];
        require(fromBalance >= value, "ERC20: insufficient balance");
        unchecked { _balances[from] = fromBalance - value; }
        _balances[to] += value;
        emit Transfer(from, to, value);
    }

    function _mint(address account, uint256 value) internal virtual {
        require(account != address(0), "ERC20: mint to zero");
        _totalSupply += value;
        _balances[account] += value;
        emit Transfer(address(0), account, value);
    }

    function _burn(address account, uint256 value) internal virtual {
        require(account != address(0), "ERC20: burn from zero");
        uint256 accountBalance = _balances[account];
        require(accountBalance >= value, "ERC20: burn exceeds balance");
        unchecked { _balances[account] = accountBalance - value; }
        _totalSupply -= value;
        emit Transfer(account, address(0), value);
    }

    function _approve(address owner_, address spender, uint256 value) internal virtual {
        require(owner_ != address(0), "ERC20: approve from zero");
        require(spender != address(0), "ERC20: approve to zero");
        _allowances[owner_][spender] = value;
        emit Approval(owner_, spender, value);
    }

    function _spendAllowance(address owner_, address spender, uint256 value) internal virtual {
        uint256 currentAllowance = allowance(owner_, spender);
        if (currentAllowance != type(uint256).max) {
            require(currentAllowance >= value, "ERC20: insufficient allowance");
            unchecked { _approve(owner_, spender, currentAllowance - value); }
        }
    }
}

/* ================= ORACLE ================= */
interface AggregatorV3Interface {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        );
}

/* ================= BRIDGE ================= */
interface ITokenBridge {
    function bridgeToken(address token, uint256 amount, string calldata destinationChain, string calldata destinationAddress) external;
}

/* ================= METADATA URI ================= */
interface IERC20MetadataURI {
    function tokenURI() external view returns (string memory);
}

/* ================= MAIN CONTRACT ================= */
contract EducationalSyntheticUSD is ERC20, Ownable, IERC20MetadataURI {
    AggregatorV3Interface public immutable oracle;
    ITokenBridge public bridge;

    uint256 public riskMultiplierBps = 10_000; // 100%
    string public metadataURI;
    string public logoURI;

    uint256 public usdPrice; // NEW: USD price management

    struct Settlement {
        uint256 ethWei;
        uint256 usdValue;
        uint256 oraclePrice;
        uint256 multiplier;
        uint256 timestamp;
        bool finalized;
        string ref;
    }

    struct BridgeRecord {
        uint256 amount;
        string destinationChain;
        string destinationAddress;
        string ref;
        uint256 timestamp;
    }

    struct PendingBroadcast {
        address user;
        string action;
        uint256 amount;
        string destinationChain;
        string destinationAddress;
        string ref;
        bool executed;
    }

    mapping(address => Settlement[]) public settlements;
    mapping(address => BridgeRecord[]) public bridgeRecords;
    mapping(address => BridgeRecord[]) public bridgeL2Records;
    mapping(uint256 => PendingBroadcast) public pendingBroadcasts;
    uint256 public nextBroadcastId;

    event OracleSwapSettled(address indexed user, uint256 ethWei, uint256 usdMinted, uint256 oraclePrice, uint256 settlementId);
    event BridgeExecuted(address indexed user, uint256 amount, string destinationChain, string destinationAddress, string ref, uint256 timestamp);
    event L2BridgeRequested(address indexed user, uint256 amount, string destinationChain, string destinationAddress, string ref, uint256 timestamp);
    event ReceivedETH(address indexed sender, uint256 amount);
    event Broadcast(address indexed user, string action, uint256 amount, string destinationChain, string destinationAddress, string ref, uint256 timestamp);
    event USDPriceUpdated(uint256 oldPrice, uint256 newPrice, uint256 timestamp); // NEW event

    constructor(
        address _oracle,
        address _bridge,
        string memory _metadataURI_,
        string memory _logoURI_,
        uint256 initialUsdPrice // NEW
    )
        ERC20("Bridge Synthetic USDC", "eUSDC1")
        Ownable(msg.sender)
    {
        oracle = AggregatorV3Interface(_oracle);
        bridge = ITokenBridge(_bridge);
        metadataURI = _metadataURI_;
        logoURI = _logoURI_;
        usdPrice = initialUsdPrice; // initialize USD price
    }

    /*//////////////////////////////////////////////////////////////
                        USD PRICE MANAGEMENT
    //////////////////////////////////////////////////////////////*/
    function setUsdPrice(uint256 newPrice) external onlyOwner {
        require(newPrice > 0, "invalid price");
        uint256 old = usdPrice;
        usdPrice = newPrice;
        emit USDPriceUpdated(old, newPrice, block.timestamp);
    }

    // ---------------- METADATA ----------------
    function tokenURI() external view override returns (string memory) { return metadataURI; }
    function getLogoURI() external view returns (string memory) { return logoURI; }

    // ---------------- ORACLE ----------------
    function oraclePriceETHUSD() public view returns (uint256) {
        (, int256 price,,,) = oracle.latestRoundData();
        require(price > 0, "Invalid oracle");
        uint8 dec = oracle.decimals();
        return uint256(price) * (10 ** (18 - dec));
    }

    // ---------------- INTERNAL BROADCAST ----------------
    function broadcastInternal(
        address user,
        string memory action,
        uint256 amount,
        string memory destinationChain,
        string memory destinationAddress,
        string memory ref
    ) internal returns (uint256) {
        uint256 broadcastId = nextBroadcastId;
        pendingBroadcasts[broadcastId] = PendingBroadcast({
            user: user,
            action: action,
            amount: amount,
            destinationChain: destinationChain,
            destinationAddress: destinationAddress,
            ref: ref,
            executed: false
        });
        nextBroadcastId++;
        return broadcastId;
    }

    function executeBroadcast(uint256 broadcastId) public onlyOwner {
        PendingBroadcast storage pb = pendingBroadcasts[broadcastId];
        require(!pb.executed, "Already executed");
        pb.executed = true;
        emit Broadcast(pb.user, pb.action, pb.amount, pb.destinationChain, pb.destinationAddress, pb.ref, block.timestamp);
    }

    // ---------------- ORACLE SWAP ----------------
    function oracleSwapETHToUSD(address to, uint256 ethAmountWei, string calldata ref) external onlyOwner {
        uint256 price = oraclePriceETHUSD();
        uint256 adjustedPrice = (price * riskMultiplierBps) / 10_000;
        uint256 usdValue = (ethAmountWei * adjustedPrice) / 1e18;

        _mint(to, usdValue);

        settlements[to].push(Settlement({
            ethWei: ethAmountWei,
            usdValue: usdValue,
            oraclePrice: price,
            multiplier: riskMultiplierBps,
            timestamp: block.timestamp,
            finalized: true,
            ref: ref
        }));

        uint256 id = broadcastInternal(to, "ORACLE_SWAP", usdValue, "", "", ref);
        executeBroadcast(id);

        emit OracleSwapSettled(to, ethAmountWei, usdValue, price, settlements[to].length - 1);
    }

    // ---------------- BRIDGE FUNCTIONS ----------------
    function bridgeOut(uint256 amount, string calldata destinationChain, string calldata destinationAddress, string calldata ref) external {
        require(balanceOf(msg.sender) >= amount, "Balance low");
        _burn(msg.sender, amount);

        uint256 ts = block.timestamp;

        bridge.bridgeToken(address(this), amount, destinationChain, destinationAddress);

        bridgeRecords[msg.sender].push(BridgeRecord({
            amount: amount,
            destinationChain: destinationChain,
            destinationAddress: destinationAddress,
            ref: ref,
            timestamp: ts
        }));

        uint256 id = broadcastInternal(msg.sender, "BRIDGE_OUT", amount, destinationChain, destinationAddress, ref);
        executeBroadcast(id);

        emit BridgeExecuted(msg.sender, amount, destinationChain, destinationAddress, ref, ts);
    }

    function bridgeOutMint(address to, uint256 amount, string calldata destinationChain, string calldata destinationAddress, string calldata ref) external onlyOwner {
        _mint(to, amount);
        uint256 ts = block.timestamp;

        bridgeRecords[to].push(BridgeRecord({
            amount: amount,
            destinationChain: destinationChain,
            destinationAddress: destinationAddress,
            ref: ref,
            timestamp: ts
        }));

        uint256 id = broadcastInternal(to, "BRIDGE_OUT_MINT", amount, destinationChain, destinationAddress, ref);
        executeBroadcast(id);

        emit BridgeExecuted(to, amount, destinationChain, destinationAddress, ref, ts);
    }

    function bridgeL2(uint256 amount, string calldata destinationChain, string calldata destinationAddress, string calldata ref) external {
        require(balanceOf(msg.sender) >= amount, "Balance low");
        _burn(msg.sender, amount);

        uint256 ts = block.timestamp;

        bridgeL2Records[msg.sender].push(BridgeRecord({
            amount: amount,
            destinationChain: destinationChain,
            destinationAddress: destinationAddress,
            ref: ref,
            timestamp: ts
        }));

        uint256 id = broadcastInternal(msg.sender, "BRIDGE_L2", amount, destinationChain, destinationAddress, ref);
        executeBroadcast(id);

        emit L2BridgeRequested(msg.sender, amount, destinationChain, destinationAddress, ref, ts);
    }

    function bridgeL2Mint(address to, uint256 amount, string calldata destinationChain, string calldata destinationAddress, string calldata ref) external onlyOwner {
        _mint(to, amount);
        uint256 ts = block.timestamp;

        bridgeL2Records[to].push(BridgeRecord({
            amount: amount,
            destinationChain: destinationChain,
            destinationAddress: destinationAddress,
            ref: ref,
            timestamp: ts
        }));

        uint256 id = broadcastInternal(to, "BRIDGE_L2_MINT", amount, destinationChain, destinationAddress, ref);
        executeBroadcast(id);

        emit L2BridgeRequested(to, amount, destinationChain, destinationAddress, ref, ts);
    }

    // ---------------- RECEIVE ETH ----------------
    receive() external payable { emit ReceivedETH(msg.sender, msg.value); }

    // ---------------- OWNER WITHDRAW ----------------
    function withdrawETH(address payable recipient) external onlyOwner {
        require(address(this).balance > 0, "No ETH to withdraw");
        recipient.transfer(address(this).balance);
    }

    // ---------------- GOVERNANCE ----------------
    function setRiskMultiplier(uint256 newBps) external onlyOwner {
        require(newBps >= 9_000, "Too low");
        riskMultiplierBps = newBps;
    }

    function setBridge(address newBridge) external onlyOwner {
        bridge = ITokenBridge(newBridge);
    }

    function mintUnsafe(address to, uint256 amount) external onlyOwner {
        _mint(to, amount);

        uint256 id = broadcastInternal(to, "MINT_UNSAFE", amount, "", "", "");
        executeBroadcast(id);
    }

    // ---------------- MARKET CAP FUNCTIONS ----------------
    function marketCap() external view returns (uint256) {
        uint256 price = oraclePriceETHUSD();
        return totalSupply() * price / 1e18;
    }

    function circulatingMarketCap() external view returns (uint256) {
        uint256 circulating = totalSupply() - balanceOf(address(this));
        uint256 price = oraclePriceETHUSD();
        return circulating * price / 1e18;
    }
}

