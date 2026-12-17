// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IRandomnessSource, IRandomnessConsumer} from "./IRandomness.sol";

/// @title ConsorcioGroup
/// @notice One consórcio group: N members each pay a monthly installment into a common fund.
///         Every period an assembly (assembleia) contemplates one member by random draw (sorteio)
///         and, if the fund allows, one more by the highest bid (lance). A contemplated member
///         receives a credit letter (carta de crédito) worth N installments and keeps paying until
///         the end. Fees: administration fee (taxa de administração) to the administrator and a
///         reserve fund (fundo de reserva) that covers contemplated members who miss payments.
contract ConsorcioGroup is IRandomnessConsumer, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ---------------------------------------------------------------- types

    enum Status {
        Forming, // accepting members
        Active, // payments and bids open for currentPeriod
        AwaitingDraw, // assembly held, waiting for randomness
        Ended, // all periods done, waiting for close()
        Closed // final balances distributed
    }

    enum Contemplation {
        None,
        Draw,
        Bid
    }

    struct Config {
        string name;
        IERC20 token;
        address administrator;
        IRandomnessSource randomness;
        uint16 memberCount; // N quotas = N periods
        uint256 installment; // fund portion per period, token units
        uint16 adminFeeBps; // on top of each installment
        uint16 reserveFeeBps; // on top of each installment
        uint64 periodDuration; // seconds
        uint8 maxMissed; // non-contemplated member is excluded after more than this many misses in a row
        uint16 exitPenaltyBps; // deducted from an excluded member's refund
    }

    struct Member {
        bool exists;
        bool excluded;
        Contemplation contemplation;
        bool creditReleased;
        uint16 remaining; // installments still owed
        uint8 missedStreak;
        uint32 contemplatedPeriod;
        uint256 fundPaid; // fund portion paid so far (basis for refunds)
        uint256 arrears; // owed back to the reserve fund
    }

    // ---------------------------------------------------------------- config (immutable after construction)

    string public name;
    IERC20 public immutable token;
    address public immutable administrator;
    IRandomnessSource public immutable randomness;
    uint16 public immutable memberCount;
    uint256 public immutable installment;
    uint16 public immutable adminFeeBps;
    uint16 public immutable reserveFeeBps;
    uint64 public immutable periodDuration;
    uint8 public immutable maxMissed;
    uint16 public immutable exitPenaltyBps;

    uint16 public constant MAX_MEMBERS = 100;
    uint16 public constant MAX_FEE_BPS = 3000;

    // ---------------------------------------------------------------- state

    Status public status;
    uint64 public startTime;
    uint32 public currentPeriod;
    uint256 public fundBalance; // common fund available for contemplations
    uint256 public reserveBalance; // fundo de reserva
    uint256 public bidEscrow; // bids held for the current period
    uint256 public creditsOutstanding; // contemplated credit not yet released
    uint256 public pendingRequestId;
    uint64 public drawRequestedAt;
    uint16 public contemplatedCount;
    uint64 public constant RETRY_AFTER = 1 hours;

    address[] internal _members;
    mapping(address => Member) public members;
    mapping(address => uint256) public creditOf; // credit letter value held for a contemplated member
    mapping(uint256 => mapping(address => bool)) public paidFor; // period => member => paid
    mapping(uint256 => mapping(address => uint16)) public bidOf; // period => member => installments offered
    mapping(uint256 => address[]) internal _bidders;
    mapping(address => uint256) public claimable; // pull payments (refunds, final distribution)

    // ---------------------------------------------------------------- events

    event Joined(address indexed member, uint256 seat);
    event GroupStarted(uint64 startTime);
    event InstallmentPaid(address indexed member, uint32 indexed period, uint16 count, uint256 amount);
    event BidPlaced(address indexed member, uint32 indexed period, uint16 installments);
    event AssemblyHeld(uint32 indexed period, uint256 requestId, uint256 eligible);
    event DrawRetried(uint32 indexed period, uint256 requestId);
    event Missed(address indexed member, uint32 indexed period, bool coveredByReserve);
    event Excluded(address indexed member, uint32 indexed period);
    event Contemplated(address indexed member, uint32 indexed period, Contemplation how, uint16 bidInstallments);
    event BidRefunded(address indexed member, uint32 indexed period, uint256 amount);
    event PeriodAdvanced(uint32 newPeriod);
    event CreditReleased(address indexed member, address indexed payee, uint256 amount);
    event ArrearsPaid(address indexed member, uint256 amount);
    event GroupClosed(uint256 distributed);
    event Withdrawn(address indexed account, uint256 amount);

    // ---------------------------------------------------------------- errors

    error BadConfig();
    error WrongStatus(Status expected, Status actual);
    error NotMember();
    error AlreadyMember();
    error GroupFull();
    error Excluded_();
    error NothingOwed();
    error TooMany();
    error AlreadyContemplated();
    error NotUpToDate();
    error PeriodNotOver();
    error OnlyRandomness();
    error UnknownRequest();
    error NotAuthorized();
    error NoCredit();
    error NothingToClaim();

    modifier inStatus(Status s) {
        if (status != s) revert WrongStatus(s, status);
        _;
    }

    constructor(Config memory c) {
        if (
            c.memberCount < 2 || c.memberCount > MAX_MEMBERS || c.installment == 0 || c.periodDuration == 0
                || c.adminFeeBps > MAX_FEE_BPS || c.reserveFeeBps > MAX_FEE_BPS || c.exitPenaltyBps > 10_000
                || c.administrator == address(0) || address(c.token) == address(0) || address(c.randomness) == address(0)
        ) revert BadConfig();
        name = c.name;
        token = c.token;
        administrator = c.administrator;
        randomness = c.randomness;
        memberCount = c.memberCount;
        installment = c.installment;
        adminFeeBps = c.adminFeeBps;
        reserveFeeBps = c.reserveFeeBps;
        periodDuration = c.periodDuration;
        maxMissed = c.maxMissed;
        exitPenaltyBps = c.exitPenaltyBps;
    }

    // ---------------------------------------------------------------- views

    /// @notice Value of the credit letter: N installments.
    function creditValue() public view returns (uint256) {
        return installment * memberCount;
    }

    /// @notice What a member pays per installment: fund portion + administration fee + reserve fee.
    function installmentTotal() public view returns (uint256) {
        return installment + _adminFee(installment) + _reserveFee(installment);
    }

    function periodEnd(uint32 period) public view returns (uint64) {
        return startTime + uint64(period + 1) * periodDuration;
    }

    function getMembers() external view returns (address[] memory) {
        return _members;
    }

    function biddersOf(uint32 period) external view returns (address[] memory addrs, uint16[] memory installments_) {
        addrs = _bidders[period];
        installments_ = new uint16[](addrs.length);
        for (uint256 i; i < addrs.length; ++i) {
            installments_[i] = bidOf[period][addrs[i]];
        }
    }

    /// @notice A member is up to date for the current period if they paid it or owe nothing.
    function isUpToDate(address m) public view returns (bool) {
        Member storage mm = members[m];
        return mm.exists && !mm.excluded && (paidFor[currentPeriod][m] || mm.remaining == 0);
    }

    function isEligibleForDraw(address m) public view returns (bool) {
        return isUpToDate(m) && members[m].contemplation == Contemplation.None;
    }

    function eligibleCount() public view returns (uint256 n) {
        for (uint256 i; i < _members.length; ++i) {
            if (isEligibleForDraw(_members[i])) ++n;
        }
    }

    // ---------------------------------------------------------------- joining

    /// @notice Buy a quota. Pays the first installment (period 0) up front.
    function join() external nonReentrant inStatus(Status.Forming) {
        if (members[msg.sender].exists) revert AlreadyMember();
        if (_members.length >= memberCount) revert GroupFull();

        members[msg.sender] = Member({
            exists: true,
            excluded: false,
            contemplation: Contemplation.None,
            creditReleased: false,
            remaining: memberCount,
            missedStreak: 0,
            contemplatedPeriod: 0,
            fundPaid: 0,
            arrears: 0
        });
        _members.push(msg.sender);
        emit Joined(msg.sender, _members.length);

        _collect(msg.sender, 1);
        paidFor[0][msg.sender] = true;
        emit InstallmentPaid(msg.sender, 0, 1, installmentTotal());

        if (_members.length == memberCount) {
            status = Status.Active;
            startTime = uint64(block.timestamp);
            emit GroupStarted(startTime);
        }
    }

    // ---------------------------------------------------------------- paying

    /// @notice Pay `count` installments. The first one settles the current period if unpaid;
    ///         the rest are prepayments (antecipação) or catch-up for missed periods.
    function pay(uint16 count) external nonReentrant inStatus(Status.Active) {
        Member storage m = _activeMember(msg.sender);
        if (count == 0 || count > m.remaining) revert TooMany();

        _collect(msg.sender, count);
        if (!paidFor[currentPeriod][msg.sender]) {
            paidFor[currentPeriod][msg.sender] = true;
            m.missedStreak = 0;
        }
        emit InstallmentPaid(msg.sender, currentPeriod, count, installmentTotal() * count);
    }

    /// @notice A contemplated member repays what the reserve fund covered for them.
    function payArrears() external nonReentrant {
        Member storage m = members[msg.sender];
        uint256 owed = m.arrears;
        if (owed == 0) revert NothingOwed();
        m.arrears = 0;
        token.safeTransferFrom(msg.sender, address(this), owed);
        // The reserve covered the fund portion; it gets that back plus its own fee.
        // The administration fee is passed through to the administrator.
        uint256 adminPart = owed * adminFeeBps / (10_000 + adminFeeBps + reserveFeeBps);
        reserveBalance += owed - adminPart;
        if (adminPart > 0) token.safeTransfer(administrator, adminPart);
        emit ArrearsPaid(msg.sender, owed);
    }

    // ---------------------------------------------------------------- bidding (lance)

    /// @notice Offer to prepay `installments_` future installments in exchange for contemplation.
    ///         The money is escrowed; it is refunded if the bid does not win. Calling again replaces the bid.
    function placeBid(uint16 installments_) external nonReentrant inStatus(Status.Active) {
        Member storage m = _activeMember(msg.sender);
        if (m.contemplation != Contemplation.None) revert AlreadyContemplated();
        if (!paidFor[currentPeriod][msg.sender]) revert NotUpToDate();
        if (installments_ == 0 || installments_ > m.remaining) revert TooMany();

        uint16 previous = bidOf[currentPeriod][msg.sender];
        if (previous == 0) {
            _bidders[currentPeriod].push(msg.sender);
        } else {
            uint256 refund = installmentTotal() * previous;
            bidEscrow -= refund;
            claimable[msg.sender] += refund;
            emit BidRefunded(msg.sender, currentPeriod, refund);
        }
        uint256 amount = installmentTotal() * installments_;
        token.safeTransferFrom(msg.sender, address(this), amount);
        bidEscrow += amount;
        bidOf[currentPeriod][msg.sender] = installments_;
        emit BidPlaced(msg.sender, currentPeriod, installments_);
    }

    // ---------------------------------------------------------------- assembly

    /// @notice Close the current period: record missed payments, then request randomness for the draw.
    ///         Anyone may call once the period has ended.
    function holdAssembly() external nonReentrant inStatus(Status.Active) {
        uint32 p = currentPeriod;
        if (block.timestamp < periodEnd(p)) revert PeriodNotOver();

        _processMissed(p);

        uint256 eligible = eligibleCount();
        if (eligible == 0 && _bidders[p].length == 0) {
            emit AssemblyHeld(p, 0, 0);
            _advance();
            return;
        }
        status = Status.AwaitingDraw;
        uint256 requestId = _requestDraw();
        emit AssemblyHeld(p, requestId, eligible);
    }

    /// @notice If the randomness callback never arrives (or failed), anyone can ask again after RETRY_AFTER.
    function retryDraw() external nonReentrant inStatus(Status.AwaitingDraw) {
        if (block.timestamp < drawRequestedAt + RETRY_AFTER) revert PeriodNotOver();
        uint256 requestId = _requestDraw();
        emit DrawRetried(currentPeriod, requestId);
    }

    function _requestDraw() internal returns (uint256 requestId) {
        drawRequestedAt = uint64(block.timestamp);
        requestId = randomness.requestRandomness();
        pendingRequestId = requestId;
    }

    function fulfillRandomness(uint256 requestId, uint256 randomWord) external nonReentrant {
        if (msg.sender != address(randomness)) revert OnlyRandomness();
        if (status != Status.AwaitingDraw || requestId != pendingRequestId) revert UnknownRequest();

        uint32 p = currentPeriod;
        uint256 credit = creditValue();

        // 1) Draw (sorteio) among eligible members, if the fund can pay a credit.
        address drawWinner;
        if (fundBalance >= credit) {
            address[] memory eligible = _eligible();
            if (eligible.length > 0) {
                drawWinner = eligible[randomWord % eligible.length];
                _contemplate(drawWinner, Contemplation.Draw, 0);
            }
        }

        // 2) Highest bid (lance). Ties are broken with the same random word.
        address bidWinner = _highestBid(p, uint256(keccak256(abi.encode(randomWord, "lance"))), drawWinner);
        if (bidWinner != address(0)) {
            uint16 k = bidOf[p][bidWinner];
            uint256 fundPart = installment * k;
            if (fundBalance + fundPart >= credit) {
                uint256 escrowed = installmentTotal() * k;
                bidEscrow -= escrowed;
                _split(escrowed, k);
                Member storage w = members[bidWinner];
                w.remaining -= k;
                w.fundPaid += fundPart;
                _contemplate(bidWinner, Contemplation.Bid, k);
            } else {
                bidWinner = address(0);
            }
        }

        // 3) Refund every losing bid.
        address[] storage bidders = _bidders[p];
        for (uint256 i; i < bidders.length; ++i) {
            address b = bidders[i];
            if (b == bidWinner) continue;
            uint256 refund = installmentTotal() * bidOf[p][b];
            bidEscrow -= refund;
            claimable[b] += refund;
            emit BidRefunded(b, p, refund);
        }

        _advance();
    }

    // ---------------------------------------------------------------- credit

    /// @notice Pay a contemplated member's credit out.
    ///         The administrator releases it to a payee (e.g. the car dealer) once the guarantee is in place
    ///         off-chain. A member who has paid everything may release it to anyone without the administrator.
    function releaseCredit(address member, address payee) external nonReentrant {
        Member storage m = members[member];
        uint256 amount = creditOf[member];
        if (amount == 0 || m.creditReleased) revert NoCredit();
        bool quitado = m.remaining == 0 && m.arrears == 0;
        if (msg.sender != administrator && !(msg.sender == member && quitado)) revert NotAuthorized();

        m.creditReleased = true;
        creditOf[member] = 0;
        creditsOutstanding -= amount;
        token.safeTransfer(payee, amount);
        emit CreditReleased(member, payee, amount);
    }

    // ---------------------------------------------------------------- closing

    /// @notice After the last period: refund members who never got a credit, then excluded members
    ///         (minus the exit penalty), then split what is left equally among members in good standing.
    function close() external nonReentrant inStatus(Status.Ended) {
        uint256 pool = fundBalance + reserveBalance;
        fundBalance = 0;
        reserveBalance = 0;
        uint256 distributed;

        // Priority 1: active members never contemplated get back what they paid into the fund.
        uint256 owed1;
        for (uint256 i; i < _members.length; ++i) {
            Member storage m = members[_members[i]];
            if (!m.excluded && m.contemplation == Contemplation.None) owed1 += m.fundPaid;
        }
        distributed += _payProRata(pool, owed1, true);
        pool -= distributed;

        // Priority 2: excluded members, minus the exit penalty.
        uint256 owed2;
        for (uint256 i; i < _members.length; ++i) {
            Member storage m = members[_members[i]];
            if (m.excluded) owed2 += _exitRefund(m);
        }
        uint256 paid2 = _payProRata(pool, owed2, false);
        pool -= paid2;
        distributed += paid2;

        // Priority 3: leftover reserve and fund split equally among members in good standing.
        uint256 good;
        for (uint256 i; i < _members.length; ++i) {
            Member storage m = members[_members[i]];
            if (!m.excluded && m.arrears == 0) ++good;
        }
        if (good > 0 && pool > 0) {
            uint256 share = pool / good;
            for (uint256 i; i < _members.length; ++i) {
                Member storage m = members[_members[i]];
                if (!m.excluded && m.arrears == 0) claimable[_members[i]] += share;
            }
            distributed += share * good;
            pool -= share * good;
        }
        // Rounding dust goes to the administrator.
        if (pool > 0) claimable[administrator] += pool;

        status = Status.Closed;
        emit GroupClosed(distributed);
    }

    function withdraw() external nonReentrant {
        uint256 amount = claimable[msg.sender];
        if (amount == 0) revert NothingToClaim();
        claimable[msg.sender] = 0;
        token.safeTransfer(msg.sender, amount);
        emit Withdrawn(msg.sender, amount);
    }

    // ---------------------------------------------------------------- internals

    function _activeMember(address a) internal view returns (Member storage m) {
        m = members[a];
        if (!m.exists) revert NotMember();
        if (m.excluded) revert Excluded_();
    }

    function _adminFee(uint256 amount) internal view returns (uint256) {
        return amount * adminFeeBps / 10_000;
    }

    function _reserveFee(uint256 amount) internal view returns (uint256) {
        return amount * reserveFeeBps / 10_000;
    }

    /// @dev Pull `count` installments from `from` and split them.
    function _collect(address from, uint16 count) internal {
        uint256 total = installmentTotal() * count;
        token.safeTransferFrom(from, address(this), total);
        _split(total, count);
        Member storage m = members[from];
        m.remaining -= count;
        m.fundPaid += installment * count;
    }

    /// @dev Route `count` installments already held by this contract: fund, reserve, administrator.
    function _split(uint256 total, uint16 count) internal {
        uint256 fundPart = installment * count;
        uint256 reservePart = _reserveFee(installment) * count;
        uint256 adminPart = total - fundPart - reservePart;
        fundBalance += fundPart;
        reserveBalance += reservePart;
        if (adminPart > 0) token.safeTransfer(administrator, adminPart);
    }

    function _processMissed(uint32 p) internal {
        for (uint256 i; i < _members.length; ++i) {
            address a = _members[i];
            Member storage m = members[a];
            if (m.excluded || m.remaining == 0 || paidFor[p][a]) continue;

            if (m.contemplation != Contemplation.None) {
                // Contemplated member already holds the credit: the reserve fund keeps the group whole.
                bool covered = reserveBalance >= installment;
                if (covered) {
                    reserveBalance -= installment;
                    fundBalance += installment;
                    m.remaining -= 1;
                    m.arrears += installmentTotal();
                }
                ++m.missedStreak;
                emit Missed(a, p, covered);
            } else {
                ++m.missedStreak;
                emit Missed(a, p, false);
                if (m.missedStreak > maxMissed) {
                    m.excluded = true;
                    emit Excluded(a, p);
                }
            }
        }
    }

    function _eligible() internal view returns (address[] memory list) {
        list = new address[](eligibleCount());
        uint256 j;
        for (uint256 i; i < _members.length; ++i) {
            if (isEligibleForDraw(_members[i])) list[j++] = _members[i];
        }
    }

    function _highestBid(uint32 p, uint256 seed, address exclude) internal view returns (address winner) {
        address[] storage bidders = _bidders[p];
        uint16 best;
        uint256 ties;
        for (uint256 i; i < bidders.length; ++i) {
            address b = bidders[i];
            if (b == exclude) continue;
            uint16 k = bidOf[p][b];
            if (k > best) {
                best = k;
                ties = 1;
            } else if (k == best) {
                ++ties;
            }
        }
        if (best == 0) return address(0);
        uint256 pick = seed % ties;
        for (uint256 i; i < bidders.length; ++i) {
            address b = bidders[i];
            if (b == exclude || bidOf[p][b] != best) continue;
            if (pick == 0) return b;
            --pick;
        }
    }

    function _contemplate(address a, Contemplation how, uint16 bidInstallments) internal {
        uint256 credit = creditValue();
        Member storage m = members[a];
        m.contemplation = how;
        m.contemplatedPeriod = currentPeriod;
        fundBalance -= credit;
        creditOf[a] = credit;
        creditsOutstanding += credit;
        ++contemplatedCount;
        emit Contemplated(a, currentPeriod, how, bidInstallments);
    }

    function _advance() internal {
        ++currentPeriod;
        pendingRequestId = 0;
        status = currentPeriod >= memberCount ? Status.Ended : Status.Active;
        emit PeriodAdvanced(currentPeriod);
    }

    function _exitRefund(Member storage m) internal view returns (uint256) {
        return m.fundPaid - m.fundPaid * exitPenaltyBps / 10_000;
    }

    /// @dev Credit `claimable` for one priority class, pro-rata if `pool` is short. Returns the amount credited.
    function _payProRata(uint256 pool, uint256 owed, bool neverContemplated) internal returns (uint256 paid) {
        if (owed == 0 || pool == 0) return 0;
        for (uint256 i; i < _members.length; ++i) {
            address a = _members[i];
            Member storage m = members[a];
            uint256 due;
            if (neverContemplated) {
                if (m.excluded || m.contemplation != Contemplation.None) continue;
                due = m.fundPaid;
            } else {
                if (!m.excluded) continue;
                due = _exitRefund(m);
            }
            uint256 amt = pool >= owed ? due : due * pool / owed;
            claimable[a] += amt;
            paid += amt;
        }
    }
}
